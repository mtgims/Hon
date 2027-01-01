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

/// Between a page's [ChapterBrowse] and its [TurnsChapters], the button that turns it.
class BrowseLink {
  _ChapterBrowseState? _browse;
  final _ready = ValueNotifier(false);

  /// How far the marks on the button moved, in pixels.
  final _moved = ValueNotifier(0.0);

  /// On the button in place of its own label: the chapter it's at, or how it's used.
  final _says = ValueNotifier<String?>(null);

  void dispose() {
    _ready.dispose();
    _moved.dispose();
    _says.dispose();
  }
}

/// A long list of chapters in [child], gone through like a camera's zoom by the button with the same
/// [link], or without one by a handle at its edge. With a mouse, a middle click scrolls it by how
/// far the mouse is from there.
class ChapterBrowse extends StatefulWidget {
  const ChapterBrowse({super.key, this.link, this.room = 0, required this.child});

  /// What [child] leaves empty at its edge, where the handle goes.
  final double room;

  /// How wide the handle's way is.
  static double roomOf(BuildContext context) => _Handle.roomOf(context);

  /// What a list of chapters has to leave empty at its edge besides, so the handle covers nothing.
  static double gutterOf(BuildContext context) {
    final browse = _Browsed.of(context)?.widget;
    return browse == null || browse.link != null ? 0 : math.max(0, _Handle.roomOf(context) - browse.room);
  }

  final BrowseLink? link;
  final Widget child;

  @override
  State<ChapterBrowse> createState() => _ChapterBrowseState();
}

class _Browsed extends InheritedWidget {
  const _Browsed(this.state, {required this.room, required this.linked, required super.child});
  final _ChapterBrowseState state;
  final double room;
  final bool linked;
  static _ChapterBrowseState? of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<_Browsed>()?.state;
  @override
  bool updateShouldNotify(_Browsed old) => old.room != room || old.linked != linked;
}

class _ChapterBrowseState extends State<ChapterBrowse> with TickerProviderStateMixin {
  /// The handle, when what it shows changed.
  final _face = ValueNotifier(0);
  late final AnimationController _back;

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

  /// The button says how it's used until this runs out.
  Timer? _hint;
  bool _hinted = false;

  /// What was last built for.
  (ChapterScale?, int?, bool, double)? _builtFor;

  /// The chapter under the pointer, counted from the first; between two while it turns.
  double _at = 0;

  /// Chapters in a pixel, and what it was when let go.
  double _zoom = 1, _from = 1;

  /// How far up the finger went.
  double _up = 0;

  /// Where the list is since it was moved from here: its end can stop it short of the chapter.
  double? _held;
  double _pixels = 0;
  bool _moved = false, _asked = false;

  @override
  void initState() {
    super.initState();
    widget.link?._browse = this;
    _back = AnimationController(vsync: this)..addListener(_zoomBack);
    _spin = AnimationController(vsync: this)..addListener(_spun);
    _ticker = createTicker(_autoScroll);
  }

  @override
  void didUpdateWidget(ChapterBrowse old) {
    super.didUpdateWidget(old);
    if (old.link == widget.link) return;
    if (old.link?._browse == this) old.link!._browse = null;
    widget.link?._browse = this;
  }

  @override
  void deactivate() {
    if (_turning) nav.bars.held = _turning = false;
    _autoStop();
    super.deactivate();
  }

  @override
  void dispose() {
    if (widget.link?._browse == this) widget.link!._browse = null;
    _ticker.dispose();
    _over.dispose();
    _auto.dispose();
    _face.dispose();
    _back.dispose();
    _spin.dispose();
    _hint?.cancel();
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
      if (widget.link case final link? when link._browse == this) link._ready.value = sight;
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
    final link = widget.link;
    if (link != null && sight && !_turning && !_hinted && !rows.scrolling && app.settings.browseHints < 3) {
      _hinted = true;
      app.settings.browseHints++;
      link._says.value = tr('Drag to browse chapters');
      _hint = Timer(Delays.browseHint, () => link._says.value = null);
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
    _up = 0;
    if (widget.link != null) {
      _hint?.cancel();
      app.settings.browseHints = 3;
      // The end of the list would bring the bar back, and lift the button under the finger.
      nav.bars.held = true;
      _say();
    }
  }

  void _turn(Offset by) {
    final scale = _scale;
    if (scale == null || !_turning) return;
    _up -= by.dy;
    _zoom = scale.zoomAt(_up);
    _slide(by.dx);
    _go(_at - by.dx * _zoom);
    _say();
  }

  void _say() => widget.link?._says.value = tr('Chapter {n}', {'n': _scale!.name(_at.round())});

  void _turnEnd() {
    if (!_turning) return;
    _turning = false;
    _at = _at.roundToDouble();
    _from = _zoom;
    _back.duration = Motion.of(Motion.slow);
    unawaited(_back.forward(from: 0));
    _face.value++;
    if (widget.link case final link?) {
      link._says.value = null;
      nav.bars.held = false;
      if ((_rows?.left ?? 0) < BarRoom.of(context)) nav.showBars();
    }
  }

  /// To a chapter whose number is asked for.
  Future<void> _ask() async {
    final said = await promptText(context, tr('Go to a chapter'), hint: _scale?.name(_at.round()) ?? '', number: true, ok: tr('Go'));
    final scale = _scale, n = double.tryParse(said?.trim().replaceAll(',', '.') ?? '');
    if (mounted && scale != null && n != null) unawaited(_turnTo(scale.from(n).toDouble()));
  }

  void _zoomBack() {
    final whole = _scale?.whole;
    if (whole == null || _turning) return;
    _zoom = _from * math.pow(whole / _from, Curves.easeOut.transform(_back.value));
    _face.value++;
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
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final list = NotificationListener<Notification>(onNotification: _scrolled, child: _Browsed(this, room: widget.room, linked: widget.link != null, child: widget.child));
    final inset = MediaQuery.paddingOf(context).bottom, handle = Padding(padding: EdgeInsets.only(top: _builtFor?.$4 ?? 0), child: _Handle(this));
    return MouseRegion(
      opaque: false,
      onEnter: (_) => _over.value = true,
      onExit: (_) => _over.value = false,
      child: Stack(children: [
        Positioned.fill(child: Listener(onPointerDown: _autoStart, child: list)),
        if (widget.link == null && _inSight)
          Positioned.fill(
            // A page with a bar of its own has both bars in its inset.
            child: inset > 0 ? Padding(padding: EdgeInsets.only(bottom: inset), child: handle) : UncoveredBottom(child: handle),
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
  // Flutter's own scrollbar, when that one shows.
  static double _bar(BuildContext context) => isDesktop(context) && app.settings.s('theme.scrollbars') != 'off' ? 12 : 0;
  static double roomOf(BuildContext context) => _wide(context) + _bar(context);

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, box) => Watch(
          on: [state._face, state._over, app.settings.part('ui.layout'), app.settings.part('theme.scrollbars'), ...Motion.parts],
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
    final shown = !desk || state._over.value || state._turning;
    final says = state._turning || held ? state._at : pointed == null ? null : state._chapterAt(share(pointed));

    final drag = GestureRecognizerFactoryWithHandlers<VerticalDragGestureRecognizer>(
      VerticalDragGestureRecognizer.new,
      (r) => r
        ..gestureSettings = const DeviceGestureSettings(touchSlop: 4)
        ..onStart = ((_) => state._turnStart())
        ..onUpdate = ((d) => state._pull(d.delta.dy / way))
        ..onEnd = ((_) => state._turnEnd())
        ..onCancel = state._turnEnd,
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
      child: RawGestureDetector(
        // The way under it takes the focus and says where the mouse is; the list, the wheel.
        behavior: HitTestBehavior.translucent,
        excludeFromSemantics: true,
        gestures: {VerticalDragGestureRecognizer: drag},
        child: IgnorePointer(child: Align(
          alignment: AlignmentDirectional.centerEnd,
          child: AnimatedContainer(
            duration: Motion.of(Motion.fast),
            width: held ? 10 : 6,
            height: high,
            margin: const EdgeInsetsDirectional.only(end: 3),
            decoration: BoxDecoration(color: held ? p.s.primary : p.muted, borderRadius: BorderRadius.circular(Radii.xs)),
          ),
        )),
      ),
    );

    return AnimatedOpacity(
      opacity: shown ? 1 : 0,
      alwaysIncludeSemantics: true,
      duration: Motion.of(Motion.medium),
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
              end: 1,
              top: top(state._share(stopped)) + high / 2 - 2,
              width: 10,
              height: 4,
              child: IgnorePointer(child: DecoratedBox(decoration: BoxDecoration(color: p.s.primary, borderRadius: BorderRadius.circular(Radii.xs)))),
            ),
          PositionedDirectional(end: 0, top: at, width: wide, height: high, child: grip),
          if (says != null)
            PositionedDirectional(
              end: wide + Gaps.min,
              top: (pointed != null && !held ? pointed : at + high / 2).clamp(20.0, math.max(20.0, height - 20)),
              child: IgnorePointer(child: FractionalTranslation(translation: const Offset(0, -.5), child: _Bubble(scale.name(says.round())))),
            ),
        ]),
      ),
    );
  }
}

/// The chapter it's at, or would go to.
class _Bubble extends StatelessWidget {
  const _Bubble(this.number);
  final String number;

  @override
  Widget build(BuildContext context) {
    final p = Palette(context);
    return ExcludeSemantics(
      child: DecoratedBox(
        decoration: BoxDecoration(color: p.s.primary, borderRadius: BorderRadius.circular(Radii.sm)),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Text(tr('Chapter {n}', {'n': number}), style: Theme.of(context).textTheme.titleSmall?.copyWith(color: p.s.onPrimary), maxLines: 1),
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

/// Turns [of] once the finger went twice [slop], before the lists and pages around take it.
GestureRecognizerFactory _pan(_ChapterBrowseState? of, double slop) => GestureRecognizerFactoryWithHandlers<PanGestureRecognizer>(
      PanGestureRecognizer.new,
      (r) => r
        ..gestureSettings = DeviceGestureSettings(touchSlop: slop)
        ..onStart = ((_) => of?._turnStart())
        ..onUpdate = ((d) => of?._turn(d.delta))
        ..onEnd = ((_) => of?._turnEnd())
        ..onCancel = (() => of?._turnEnd()),
    );

/// Dragging [child], a button, turns through the chapters of the [ChapterBrowse] with the same [link],
/// and holding it asks for one's number. While they're in sight it has a browse's marks, which move
/// with the list.
class TurnsChapters extends StatelessWidget {
  const TurnsChapters({super.key, required this.link, required this.child});
  final BrowseLink link;
  final Widget child;

  static const _period = 40.0;

  @override
  Widget build(BuildContext context) => Watch(
        on: [link._ready, ...Motion.parts],
        builder: (context, button) {
          final ready = link._ready.value;
          return Semantics(
            customSemanticsActions: ready ? {CustomSemanticsAction(label: tr('Go to a chapter')): () => link._browse?._ask()} : null,
            child: RawGestureDetector(
              excludeFromSemantics: true,
              gestures: {
                if (ready) ...{
                  PanGestureRecognizer: _pan(link._browse, 5),
                  LongPressGestureRecognizer: GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
                    LongPressGestureRecognizer.new,
                    (r) => r
                      ..onLongPress = () {
                        haptic();
                        link._browse?._ask();
                      },
                  ),
                  TapGestureRecognizer: GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
                    TapGestureRecognizer.new,
                    (r) => r.onSecondaryTap = () => link._browse?._ask(),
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
                    child: ValueListenableBuilder(
                      valueListenable: link._says,
                      builder: (context, _, marks) => AnimatedOpacity(
                        // The hint's second line reaches down to them with large text.
                        opacity: ready && !(link._browse?._hint?.isActive ?? false) ? 1 : 0,
                        duration: Motion.of(Motion.medium),
                        child: marks,
                      ),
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

/// The label of a button in [TurnsChapters]: [child], or the chapter it's at.
class TurnedLabel extends StatelessWidget {
  const TurnedLabel({super.key, required this.link, required this.child});
  final BrowseLink link;
  final Widget child;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
        valueListenable: link._says,
        builder: (context, says, own) => says == null ? own! : SlotLabel(says, textAlign: TextAlign.start),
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

/// The rows a [ChapterBrowse] around them goes through.
class BrowseRows extends StatefulWidget {
  const BrowseRows({super.key, required this.scale, required this.newestFirst, required this.stopped, required this.rowHeight, required this.rowOf, required this.chapterAt, required this.sliver});

  /// Null while there's nothing to turn through.
  final ChapterScale? scale;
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
  State<BrowseRows> createState() => _BrowseRowsState();
}

class _BrowseRowsState extends State<BrowseRows> {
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

  bool get scrolling => _scroll.isScrollingNotifier.value;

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
