import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/l10n.dart';
import 'kit/kit.dart';
import 'navigation.dart';
import 'chapter_scale.dart';
import 'tokens.dart';
import 'widgets.dart' show Watch, promptText;

final _scales = Expando<ChapterScale>();

/// How [list], in the order it's shown in, counts from its first; null when it's short enough to scroll.
ChapterScale? chapterScale(List<ChapterEntry> list, {required bool newestFirst}) {
  if (list.length < 100) return null;
  final scale = _scales[list] ??= ChapterScale([for (final e in newestFirst ? list.reversed : list) e.chapter.number]);
  return scale.numberAt(scale.last) < 100 ? null : scale;
}

/// A long list of chapters in [child], gone through by a handle at its edge. With a mouse, a middle
/// click scrolls it by how far the mouse is from there.
class ChapterBrowse extends StatefulWidget {
  const ChapterBrowse({super.key, this.room = 0, this.bottom = 0, required this.child});

  /// What [child] leaves empty at its edge, where the handle goes.
  final double room;

  /// What floats over its end when all of it shows: the handle's way would change as a bar folds.
  final double bottom;

  /// How wide the handle's way is.
  static double roomOf(BuildContext context) => _Handle.roomOf(context);

  /// What a list of chapters has to leave empty at its edge besides, so the handle covers nothing.
  /// On touch it's there only after a scroll, and lets a tap through to what's under it.
  static double gutterOf(BuildContext context) {
    final browse = _Browsed.of(context)?.widget;
    return browse == null || !isDesktop(context) ? 0 : math.max(0, _Handle.roomOf(context) - browse.room);
  }

  final Widget child;

  @override
  State<ChapterBrowse> createState() => _ChapterBrowseState();
}

class _Browsed extends InheritedWidget {
  const _Browsed(this.state, {required this.room, required super.child});
  final _ChapterBrowseState state;
  final double room;
  static _ChapterBrowseState? of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<_Browsed>()?.state;
  @override
  bool updateShouldNotify(_Browsed old) => old.room != room;
}

class _ChapterBrowseState extends State<ChapterBrowse> with TickerProviderStateMixin {
  /// The handle, when what it shows changed.
  final _face = ValueNotifier(0);
  /// Turns by itself to a place picked on it.
  late final AnimationController _spin;
  double _spinFrom = 0, _spinTo = 0;

  final _focus = FocusNode(debugLabel: 'chapter handle');

  _BrowseRowsState? _rows;
  ChapterScale? get _scale => _rows?.widget.scale;
  bool _inSight = false, _turning = false;

  /// The mouse is over the list, and where over the handle's way.
  final _over = ValueNotifier(false);
  double? _pointed;

  /// A middle click's place and the mouse's, while it scrolls.
  final _auto = ValueNotifier<Offset?>(null);
  Offset _mouse = Offset.zero;
  int? _click;
  Duration _since = Duration.zero, _ticked = Duration.zero;
  late final Ticker _ticker;

  /// On touch, the list was scrolled a moment ago: the handle shows until [_fade] runs out.
  final _recent = ValueNotifier(false);
  Timer? _fade;

  /// What was last built for.
  (ChapterScale?, int?, bool, double)? _builtFor;

  /// The chapter under the pointer, counted from the first; between two while it turns.
  double _at = 0;

  /// Where the list is since it was moved from here: its end can stop it short of the chapter.
  double? _held;
  bool _moved = false, _asked = false;

  /// Rows are going by faster than they can be used: those built now are light.
  bool get _hurried => _slowed?.isActive ?? false;
  Timer? _slowed;

  /// Light ones on screen, to be made whole.
  final _light = <_BrowsedRowState>{};

  void _hurry() {
    _slowed?.cancel();
    _slowed = Timer(Delays.rows, _fill);
  }

  /// One a frame: together they would take several.
  void _fill([_]) {
    if (!mounted || _hurried || _light.isEmpty) return;
    final row = _light.first;
    _light.remove(row);
    row._fill();
    SchedulerBinding.instance.scheduleFrameCallback(_fill);
  }

  @override
  void initState() {
    super.initState();
    _spin = AnimationController(vsync: this)..addListener(_spun);
    _ticker = createTicker(_autoScroll);
  }

  @override
  void deactivate() {
    if (_turning) nav.bars.held = _turning = false;
    _autoStop();
    super.deactivate();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _over.dispose();
    _auto.dispose();
    _face.dispose();
    _spin.dispose();
    _slowed?.cancel();
    _fade?.cancel();
    _recent.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _attach(_BrowseRowsState rows) {
    _rows = rows;
    _held = null;
    _look();
  }

  void _detach(_BrowseRowsState rows) {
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
    final now = (scale, rows?.widget.stopped, sight, sight ? rows.bars : 0.0);
    if (now != _builtFor) {
      setState(() {
        _builtFor = now;
        _inSight = sight;
      });
      _face.value++;
    }
    if (rows == null || scale == null) return;
    final pixels = rows.pixels, was = _at;
    if (_moved) {
      _moved = false;
      _held = pixels;
    } else if (!_turning && !_spin.isAnimating && pixels != _held) {
      _held = null;
      _at = rows.top;
    }
    _at = _at.clamp(0, scale.last.toDouble());
    if (_at != was) _face.value++;
  }

  void _reveal() {
    if (!_inSight || isDesktop(context)) return;
    _recent.value = true;
    _fade?.cancel();
    _fade = Timer(Delays.handle, () => _recent.value = false);
  }

  bool _scrolled(Notification n) {
    if (n is ScrollUpdateNotification || n is ScrollMetricsNotification || n is ScrollEndNotification) _look();
    if (n is ScrollUpdateNotification && n.metrics.axis == Axis.vertical) _reveal();
    return false;
  }

  Future<void> _turnTo(double to) async {
    _spinFrom = _at;
    _spinTo = to;
    _spin.duration = Motion.of(Motion.slow);
    // Given up when a finger stops it on the way.
    await _spin.forward(from: 0).orCancel.catchError((Object _) {}, test: (e) => e is TickerCanceled);
  }

  void _spun() {
    final t = _spin.value;
    _go(t == 1 ? _spinTo : _spinFrom + (_spinTo - _spinFrom) * Curves.easeInOutCubic.transform(t));
  }

  void _go(double to) {
    final scale = _scale;
    if (scale == null) return;
    _at = to.clamp(0, scale.last.toDouble());
    _moved = true;
    _rows!.jump(_at);
    _look();
    _face.value++;
  }

  void _turnStart() {
    if (_scale == null) return;
    _spin.stop();
    _turning = true;
    // The bar would come and go with every pull.
    nav.bars.held = true;
    if (!isDesktop(context)) haptic();
    _reveal();
    _face.value++;
  }

  void _turnEnd() {
    if (!_turning) return;
    _turning = nav.bars.held = false;
    if ((_rows?.left ?? 0) < BarRoom.of(context)) nav.showBars();
    _reveal();
    _face.value++;
  }

  /// To a chapter whose number is asked for.
  Future<void> _ask() async {
    final said = await promptText(context, tr('Go to a chapter'), hint: _scale?.name(_at.round()) ?? '', number: true, ok: tr('Go'));
    final scale = _scale, n = double.tryParse(said?.trim().replaceAll(',', '.') ?? '');
    if (mounted && scale != null && n != null) unawaited(_turnTo(scale.from(n).toDouble()));
  }

  /// How far down its way the handle is, from 0 to 1, and the chapter there.
  double _share(num chapter) {
    final last = _scale!.last;
    return _rows!.widget.newestFirst ? 1 - chapter / last : chapter / last;
  }

  double _chapterAt(double share) => _share(share.clamp(0, 1) * _scale!.last) * _scale!.last;

  /// The handle moved by [share] of its way.
  void _pull(double share) {
    if (_scale == null || !_turning) return;
    _go(_chapterAt(_share(_at) + share));
  }

  void _autoStart(PointerDownEvent e) {
    if (e.buttons != kMiddleMouseButton || e.kind != PointerDeviceKind.mouse || _scale == null || _auto.value != null) return;
    _spin.stop();
    _mouse = e.position;
    _click = e.pointer;
    _since = e.timeStamp;
    _ticked = Duration.zero;
    _auto.value = e.position;
    GestureBinding.instance.pointerRouter.addGlobalRoute(_autoPointer);
    HardwareKeyboard.instance.addHandler(_autoKey);
    _ticker.start();
  }

  void _autoStop() {
    if (_auto.value == null) return;
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_autoPointer);
    HardwareKeyboard.instance.removeHandler(_autoKey);
    _ticker.stop();
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? _auto.value = null : null);
    } else {
      _auto.value = null;
    }
  }

  bool _autoKey(KeyEvent e) {
    if (e is! KeyDownEvent) return false;
    _autoStop();
    return e.logicalKey == LogicalKeyboardKey.escape;
  }

  void _autoPointer(PointerEvent e) {
    switch (e) {
      case PointerHoverEvent() || PointerMoveEvent():
        _mouse = e.position;
      // A click leaves it going, a button held scrolls until it's let go.
      case PointerUpEvent() when (_mouse - _auto.value!).distance > _still || e.timeStamp - _since > const Duration(milliseconds: 300):
        _autoStop();
      case PointerDownEvent() when e.pointer != _click:
        _autoStop();
      case PointerScrollEvent():
        _autoStop();
      default:
    }
  }

  static const _still = 12.0;

  void _autoScroll(Duration now) {
    final rows = _rows, from = _auto.value;
    final passed = (now - _ticked).inMicroseconds / Duration.microsecondsPerSecond;
    _ticked = now;
    if (rows == null || from == null) return;
    final down = _mouse.dy - from.dy, far = ((down.abs() - _still) / 240).clamp(0.0, 1.0);
    if (far == 0) return;
    // From a slow read to the whole list in two seconds.
    const slow = 120.0;
    final fast = math.max(slow * 10, rows.length / 2);
    final by = slow * (math.pow(fast / slow, far) - (1 - far)) * passed * down.sign;
    if (rows.scrollBy(by)) return;
    _go(_at + by / rows.length * _scale!.last * (rows.widget.newestFirst ? -1 : 1));
  }

  void _point(double? y) {
    if (y == _pointed) return;
    _pointed = y;
    _face.value++;
  }

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    final scale = _scale;
    if (scale == null || e is KeyUpEvent || HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isAltPressed || HardwareKeyboard.instance.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    final now = _at.roundToDouble();
    final to = switch (e.logicalKey) {
      LogicalKeyboardKey.arrowRight || LogicalKeyboardKey.arrowUp => now + 1,
      LogicalKeyboardKey.arrowLeft || LogicalKeyboardKey.arrowDown => now - 1,
      LogicalKeyboardKey.pageUp => now + 100,
      LogicalKeyboardKey.pageDown => now - 100,
      LogicalKeyboardKey.home => 0.0,
      LogicalKeyboardKey.end => scale.last.toDouble(),
      _ => null,
    };
    if (to == null) return KeyEventResult.ignored;
    _spin.stop();
    _go(to);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final list = NotificationListener<Notification>(onNotification: _scrolled, child: _Browsed(this, room: widget.room, child: widget.child));
    final bottom = math.max(widget.bottom, MediaQuery.paddingOf(context).bottom);
    return MouseRegion(
      opaque: false,
      onEnter: (_) => _over.value = true,
      onExit: (_) => _over.value = false,
      child: Stack(children: [
        Positioned.fill(child: Listener(onPointerDown: _autoStart, child: list)),
        if (_inSight)
          Positioned.fill(
            child: Padding(padding: EdgeInsets.only(top: _builtFor?.$4 ?? 0, bottom: bottom), child: _Handle(this)),
          ),
        Positioned.fill(child: _AutoMark(this)),
      ]),
    );
  }
}

/// The handle at the list's edge, and the way it goes.
class _Handle extends StatelessWidget {
  const _Handle(this.state);
  final _ChapterBrowseState state;

  static double _wide(BuildContext context) => isDesktop(context) ? 18 : 32;
  // A list's own margin: a tap further in is for what's under the handle.
  static const _tap = 20.0;
  // Flutter's own scrollbar, when that one shows.
  static double _bar(BuildContext context) => isDesktop(context) && app.settings.s('theme.scrollbars') != 'off' ? 12 : 0;
  static double roomOf(BuildContext context) => _wide(context) + _bar(context);

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, box) => Watch(
          on: [state._face, state._over, state._recent, app.settings.part('ui.layout'), app.settings.part('theme.scrollbars'), ...Motion.parts],
          builder: (context, _) => _build(context, box.maxHeight),
        ),
      );

  Widget _build(BuildContext context, double height) {
    final rows = state._rows, scale = state._scale;
    if (rows == null || scale == null) return const SizedBox.shrink();
    final p = Palette(context), desk = isDesktop(context), now = state._at.round(), stopped = rows.widget.stopped;
    final high = desk ? 48.0 : 56.0, wide = _wide(context), way = math.max(1.0, height - high - 2 * Gaps.min);
    double top(double share) => Gaps.min + way * share;
    double share(double y) => (y - Gaps.min - high / 2) / way;
    final at = top(state._share(state._at)), pointed = state._turning ? null : state._pointed;
    final held = state._turning || pointed != null && (pointed - at - high / 2).abs() < high / 2;
    final shown = state._turning || (desk ? state._over.value : state._recent.value);
    final says = state._turning || held ? state._at : pointed == null ? null : state._chapterAt(share(pointed));

    final drag = GestureRecognizerFactoryWithHandlers<VerticalDragGestureRecognizer>(
      VerticalDragGestureRecognizer.new,
      (r) => r
        ..gestureSettings = const DeviceGestureSettings(touchSlop: 4)
        ..onDown = ((_) => state._reveal())
        ..onStart = ((_) => state._turnStart())
        ..onUpdate = ((d) => state._pull(d.delta.dy / way))
        ..onEnd = ((_) => state._turnEnd())
        ..onCancel = state._turnEnd,
    );
    final pill = Align(
      alignment: AlignmentDirectional.centerEnd,
      child: AnimatedContainer(
        duration: Motion.of(Motion.fast),
        curve: Curves.easeOut,
        width: desk ? (held ? 10 : 6) : (held ? 14 : 8),
        height: desk || held ? high : 48,
        margin: EdgeInsetsDirectional.only(end: desk ? 3 : 4),
        decoration: BoxDecoration(color: held || !desk ? p.s.primary : p.muted, borderRadius: BorderRadius.circular(desk ? Radii.xs : Radii.sm)),
      ),
    );
    final grip = Semantics(
      container: true,
      slider: true,
      label: tr('Go to a chapter'),
      value: scale.name(now),
      increasedValue: scale.name(math.min(scale.last, now + 1)),
      decreasedValue: scale.name(math.max(0, now - 1)),
      onIncrease: () => state._go(now + 1),
      onDecrease: () => state._go(now - 1),
      onTap: desk ? null : state._ask,
      child: Align(
        alignment: AlignmentDirectional.centerEnd,
        child: SizedBox(
          width: wide,
          child: RawGestureDetector(
            // The way under it takes the focus and says where the mouse is; the list, the wheel.
            behavior: HitTestBehavior.translucent,
            excludeFromSemantics: true,
            gestures: {if (desk || shown) VerticalDragGestureRecognizer: drag},
            child: Stack(children: [
              if (!desk && shown)
                PositionedDirectional(
                  end: 0,
                  top: 0,
                  bottom: 0,
                  width: _tap,
                  child: GestureDetector(behavior: HitTestBehavior.translucent, excludeFromSemantics: true, onTap: state._ask),
                ),
              Positioned.fill(child: IgnorePointer(child: pill)),
            ]),
          ),
        ),
      ),
    );

    return AnimatedOpacity(
      opacity: shown ? 1 : 0,
      alwaysIncludeSemantics: true,
      duration: Motion.of(Motion.medium),
      // On touch it comes in from the edge.
      child: AnimatedSlide(
        offset: shown || desk ? Offset.zero : Offset(Directionality.of(context) == TextDirection.ltr ? .05 : -.05, 0),
        duration: Motion.of(Motion.medium),
        curve: Curves.easeOut,
        child: Padding(
          padding: EdgeInsetsDirectional.only(end: _bar(context)),
          child: Stack(children: [
            if (desk)
              PositionedDirectional(
                end: 0,
                top: 0,
                bottom: 0,
                width: wide,
                child: Focus(
                  focusNode: state._focus,
                  onKeyEvent: state._key,
                  child: MouseRegion(
                    opaque: false,
                    hitTestBehavior: HitTestBehavior.translucent,
                    onHover: (e) => state._point(e.localPosition.dy),
                    onExit: (_) => state._point(null),
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      excludeFromSemantics: true,
                      onTapUp: (d) {
                        state._focus.requestFocus();
                        final y = d.localPosition.dy;
                        if ((y - at - high / 2).abs() > high / 2) unawaited(state._turnTo(state._chapterAt(share(y)).roundToDouble()));
                      },
                    ),
                  ),
                ),
              ),
            if (stopped != null)
              PositionedDirectional(
                end: desk ? 1 : 5,
                top: top(state._share(stopped)) + high / 2 - (desk ? 2 : 3),
                width: desk ? 10 : 6,
                height: desk ? 4 : 6,
                child: IgnorePointer(child: DecoratedBox(decoration: BoxDecoration(color: p.s.primary, borderRadius: BorderRadius.circular(Radii.xs)))),
              ),
            PositionedDirectional(end: 0, top: at, width: desk ? wide : 48, height: high, child: grip),
            PositionedDirectional(
              end: desk ? wide + Gaps.min : 72,
              top: (pointed != null && !held ? pointed : at + high / 2).clamp(20.0, math.max(20.0, height - 20)),
              child: IgnorePointer(
                child: FractionalTranslation(
                  translation: const Offset(0, -.5),
                  child: AnimatedSwitcher(
                    duration: Motion.of(Motion.fast),
                    switchInCurve: Curves.easeOutBack,
                    switchOutCurve: Curves.easeIn,
                    transitionBuilder: (child, a) => ScaleTransition(
                      scale: a,
                      alignment: AlignmentDirectional.centerEnd.resolve(Directionality.of(context)),
                      child: child,
                    ),
                    child: says == null ? const SizedBox.shrink() : _Bubble(scale.name(says.round()), key: const ValueKey('bubble')),
                  ),
                ),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

/// The chapter it's at, or would go to.
class _Bubble extends StatelessWidget {
  const _Bubble(this.number, {super.key});
  final String number;

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), text = Theme.of(context).textTheme, desk = isDesktop(context);
    return ExcludeSemantics(
      child: Material(
        color: p.s.primary,
        elevation: desk ? 0 : 3,
        borderRadius: BorderRadius.circular(desk ? Radii.sm : Radii.lg),
        child: Padding(
          padding: desk ? const EdgeInsets.symmetric(horizontal: 12, vertical: 6) : const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Text(tr('Chapter {n}', {'n': number}), style: (desk ? text.titleSmall : text.titleMedium)?.copyWith(color: p.s.onPrimary), maxLines: 1),
        ),
      ),
    );
  }
}

/// Where a middle click was, and the chapter at the top, while it scrolls.
class _AutoMark extends StatelessWidget {
  const _AutoMark(this.state);
  final _ChapterBrowseState state;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
        valueListenable: state._auto,
        builder: (context, from, _) {
          if (from == null) return const SizedBox.shrink();
          final p = Palette(context), at = (context.findAncestorRenderObjectOfType<RenderBox>()!).globalToLocal(from);
          return MouseRegion(
            cursor: SystemMouseCursors.allScroll,
            // The click that ends it does nothing else.
            child: Listener(
              behavior: HitTestBehavior.opaque,
              child: Stack(clipBehavior: Clip.none, children: [
                const Positioned.fill(child: SizedBox.expand()),
                Positioned(
                  left: at.dx - 18,
                  top: at.dy - 18,
                  width: 36,
                  height: 36,
                  child: DecoratedBox(
                    decoration: BoxDecoration(color: p.raised, shape: BoxShape.circle, border: Border.all(color: p.border)),
                    child: const Icon(Icons.unfold_more, size: 20),
                  ),
                ),
                if (state._inSight)
                  Positioned(
                    left: at.dx + 18 + Gaps.min,
                    top: at.dy,
                    child: FractionalTranslation(
                      translation: const Offset(0, -.5),
                      child: ListenableBuilder(
                        listenable: state._face,
                        builder: (context, _) => state._scale == null ? const SizedBox.shrink() : _Bubble(state._scale!.name(state._at.round())),
                      ),
                    ),
                  ),
              ]),
            ),
          );
        },
      );
}

/// The rows a [ChapterBrowse] around them goes through.
class BrowseRows extends StatefulWidget {
  const BrowseRows({super.key, required this.scale, required this.newestFirst, required this.stopped, required this.rowHeight, required this.rowOf, required this.chapterAt, required this.count, required this.builder});

  /// Null while there's nothing to turn through.
  final ChapterScale? scale;
  final bool newestFirst;

  /// The chapter the user stopped at, counted from the first; null when none was begun.
  final int? stopped;

  /// Of every row, when they're all as tall.
  final double? rowHeight;

  /// The row a chapter of the list is on, and the chapter on a row or after it.
  final int Function(int chapter) rowOf, chapterAt;

  final int count;
  final IndexedWidgetBuilder builder;

  @override
  State<BrowseRows> createState() => _BrowseRowsState();
}

class _BrowseRowsState extends State<BrowseRows> {
  /// Apart, as one list can take the other's place while that one's rows are still there.
  final _even = _Parts(), _uneven = _Parts();
  _ChapterBrowseState? _browse;

  ScrollPosition get _scroll => Scrollable.of(context, axis: Axis.vertical).position;
  RenderProxySliver get _sliver => context.findRenderObject()! as RenderProxySliver;
  double get pixels => _scroll.pixels;

  /// Still to scroll.
  double get left => _scroll.maxScrollExtent - _scroll.pixels;
  double get length => math.max(1, _scroll.maxScrollExtent);

  /// Whether it did: not when that would build every row on the way.
  bool scrollBy(double by) {
    if (widget.rowHeight == null && by.abs() > _scroll.viewportDimension) return false;
    _scroll.jumpTo((_scroll.pixels + by).clamp(_scroll.minScrollExtent, _scroll.maxScrollExtent));
    return true;
  }

  /// The list is what's on screen, not what's over it.
  bool get inSight => _sliver.geometry != null && _sliver.constraints.precedingScrollExtent - pixels < _scroll.viewportDimension / 2;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final browse = _Browsed.of(context);
    if (browse == _browse) return;
    _browse?._detach(this);
    _browse = browse?.._attach(this);
  }

  @override
  void didUpdateWidget(BrowseRows old) {
    super.didUpdateWidget(old);
    if (old.scale != widget.scale || old.stopped != widget.stopped || old.newestFirst != widget.newestFirst) _browse?._attach(this);
  }

  @override
  void dispose() {
    _browse?._detach(this);
    super.dispose();
  }

  /// The page's own bars over the list's top.
  double get bars {
    RenderObject top = _sliver;
    while (top.parent is! RenderViewport) {
      top = top.parent!;
    }
    final view = top.parent! as RenderViewport;
    var pinned = 0.0;
    for (var s = view.childBefore(top as RenderSliver); s != null; s = view.childBefore(s)) {
      pinned += s.geometry!.maxScrollObstructionExtent;
    }
    return pinned;
  }

  /// What stays over the list's top as it scrolls.
  double get _pinned => bars + (PlainRows.of(context) ? TopFade.height : 0);

  double _turned(double chapter) => widget.newestFirst ? widget.scale!.last - chapter : chapter;

  /// The chapter at the top of the list, counted from the first; between two as its row leaves.
  double get top {
    final scroll = _scroll, sliver = _sliver, last = widget.scale!.last;
    final down = math.max(0.0, scroll.pixels + _pinned - sliver.constraints.precedingScrollExtent);
    final at = switch (widget.rowHeight) { final height? => down / height, null => (sliver.child! as _RenderJumpRows).rowAt(down) };
    final row = at.floor(), chapter = widget.chapterAt(row);
    final top = math.min(last.toDouble(), chapter + (widget.chapterAt(row + 1) - chapter) * (at - row));
    // The last screen of rows never gets to the top, so it's counted in on the way there.
    final end = 1 - left / scroll.viewportDimension;
    return _turned(end <= 0 ? top : top + (last - top) * math.min(1, end));
  }

  /// Moved further than this in a frame, more than a row or two are new.
  static const _far = 100.0;

  /// Puts [chapter] at the top, without building the rows on the way.
  void jump(double chapter) {
    final scroll = _scroll, sliver = _sliver, turned = _turned(chapter), row = widget.rowOf(turned.floor()), part = turned - turned.floor();
    final at = switch (widget.rowHeight) { final height? => (row + part) * height, null => (sliver.child! as _RenderJumpRows).startAt(row, part) };
    final to = (sliver.constraints.precedingScrollExtent + at - _pinned).clamp(0.0, math.max(0.0, scroll.maxScrollExtent)).toDouble();
    if ((to - scroll.pixels).abs() > _far) _browse?._hurry();
    scroll.jumpTo(to);
    // How long the list is was a guess until its last rows were built.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && scroll.hasPixels && scroll.pixels > scroll.maxScrollExtent) scroll.jumpTo(scroll.maxScrollExtent);
    });
  }

  @override
  Widget build(BuildContext context) {
    final parts = widget.rowHeight == null ? _uneven : _even;
    final rows = SliverChildBuilderDelegate(
      (context, i) => RepaintBoundary(key: parts.of(i), child: IndexedSemantics(index: i, child: widget.builder(context, i))),
      childCount: widget.count,
      addAutomaticKeepAlives: false,
      addRepaintBoundaries: false,
      addSemanticIndexes: false,
    );
    return _Rows(
      sliver: switch (widget.rowHeight) {
        // All as tall, so opening far down the list builds only what's there.
        final height? => _EvenRows(parts: parts, itemExtent: height, delegate: rows),
        null => _JumpRows(parts: parts, delegate: rows),
      },
    );
  }
}

/// A row of a list in [BrowseRows]. [builder] is told to build it light while rows go by too fast to
/// be used: looking the same, but doing nothing. It's whole again once they slow down.
class BrowsedRow extends StatefulWidget {
  const BrowsedRow({super.key, required this.builder});
  final Widget Function(BuildContext context, bool light) builder;

  @override
  State<BrowsedRow> createState() => _BrowsedRowState();
}

class _BrowsedRowState extends State<BrowsedRow> {
  _ChapterBrowseState? _browse;
  var _light = false;

  @override
  void initState() {
    super.initState();
    _browse = context.getInheritedWidgetOfExactType<_Browsed>()?.state;
    if (_browse case final browse? when browse._hurried) {
      _light = true;
      browse._light.add(this);
    }
  }

  void _fill() => setState(() => _light = false);

  @override
  void didUpdateWidget(BrowsedRow old) {
    super.didUpdateWidget(old);
    if (!_light && (_browse?._hurried ?? false)) {
      _light = true;
      _browse!._light.add(this);
    }
  }

  @override
  void dispose() {
    _browse?._light.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _light);
}

class _Rows extends SingleChildRenderObjectWidget {
  const _Rows({required Widget sliver}) : super(child: sliver);
  @override
  RenderObject createRenderObject(BuildContext context) => _RenderRows();
}

class _RenderRows extends RenderProxySliver {}

/// The widgets of rows gone from the list, for those that come: by its key a row takes over all
/// that one was made of, and only what it says changes. A pull swaps every row in each frame, and
/// making them anew takes several.
class _Parts {
  final _used = <int, GlobalKey>{};
  final _free = <GlobalKey>[];

  GlobalKey of(int row) => _used[row] ??= _free.isEmpty ? GlobalKey() : _free.removeLast();

  void gone(int row) {
    if (_used.remove(row) case final key?) _free.add(key);
  }
}

mixin _Recycles on RenderSliverMultiBoxAdaptor {
  _Parts get parts;

  @override
  void collectGarbage(int leadingGarbage, int trailingGarbage) {
    final gone = <int>[];
    var first = firstChild, last = lastChild;
    for (var i = 0; i < leadingGarbage; i++) {
      gone.add(indexOf(first!));
      first = childAfter(first);
    }
    for (var i = 0; i < trailingGarbage; i++) {
      gone.add(indexOf(last!));
      last = childBefore(last);
    }
    super.collectGarbage(leadingGarbage, trailingGarbage);
    gone.forEach(parts.gone);
  }
}

class _EvenRows extends SliverFixedExtentList {
  const _EvenRows({required this.parts, required super.itemExtent, required super.delegate});
  final _Parts parts;

  @override
  RenderSliverFixedExtentList createRenderObject(BuildContext context) => _RenderEvenRows(childManager: context as SliverMultiBoxAdaptorElement, itemExtent: itemExtent, parts: parts);
}

class _RenderEvenRows extends RenderSliverFixedExtentList with _Recycles {
  _RenderEvenRows({required super.childManager, required super.itemExtent, required this.parts});
  @override
  final _Parts parts;
}

/// A list of rows of any height that can start over at one far away.
class _JumpRows extends SliverMultiBoxAdaptorWidget {
  const _JumpRows({required this.parts, required super.delegate});
  final _Parts parts;

  @override
  RenderSliverMultiBoxAdaptor createRenderObject(BuildContext context) => _RenderJumpRows(childManager: context as SliverMultiBoxAdaptorElement, parts: parts);
}

class _RenderJumpRows extends RenderSliverList with _Recycles {
  _RenderJumpRows({required super.childManager, required this.parts});
  @override
  final _Parts parts;

  (int, double)? _start;

  /// Where the row [index] is, and [part] of it further. One not built starts the list over there, at a guess of how tall the
  /// rows before it are; [RenderSliverList] puts that right as they're scrolled to.
  double startAt(int index, double part) {
    final first = firstChild, last = lastChild;
    if (first == null || last == null) return 0;
    for (RenderBox? c = first; c != null; c = childAfter(c)) {
      if (indexOf(c) == index) return childScrollOffset(c)! + paintExtentOf(c) * part;
    }
    final from = indexOf(first), begin = childScrollOffset(first)!;
    final each = (childScrollOffset(last)! + paintExtentOf(last) - begin) / (indexOf(last) - from + 1);
    final at = index == 0 ? 0.0 : math.max(0.0, begin + (index - from) * each);
    _start = (index, at);
    markNeedsLayout();
    return at;
  }

  /// The row [down] the list, of those built, and how much of it is above there.
  double rowAt(double down) {
    var c = firstChild;
    if (c == null) return 0;
    for (var next = childAfter(c); next != null && childScrollOffset(next)! <= down; next = childAfter(next)) {
      c = next;
    }
    return indexOf(c!) + ((down - childScrollOffset(c)!) / math.max(1, paintExtentOf(c))).clamp(0, 1);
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
