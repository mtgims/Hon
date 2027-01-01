import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../platform/wheel_claims.dart';
import 'kit/kit.dart';
import 'tokens.dart';

/// How every list in Hon scrolls.
class HonScroll extends MaterialScrollBehavior {
  const HonScroll({this.scrollbars = true});
  final bool scrollbars;

  @override
  Widget buildScrollbar(BuildContext context, Widget child, ScrollableDetails details) => scrollbars ? super.buildScrollbar(context, child, details) : child;

  @override
  Widget buildOverscrollIndicator(BuildContext context, Widget child, ScrollableDetails details) {
    final inner = super.buildOverscrollIndicator(context, child, details);
    final list = context is StatefulElement ? context.state : null;
    return list is ScrollableState ? _Wheel(list, child: inner) : inner;
  }

  @override
  bool shouldNotify(HonScroll oldDelegate) => scrollbars != oldDelegate.scrollbars;
}

/// How far the wheel moves a list: each notch further the longer it's turned fast.
class WheelSpeed {
  /// A notch as the system sends it, in pixels.
  static final notch = Platform.isLinux ? 53.0 : 100.0;
  static const _most = 5.0;

  var _run = 0.0;
  Duration? _last;

  /// The pixels to move for [sent] ones at [time].
  double of(double sent, Duration time, String speed) {
    final since = _last == null ? double.infinity : (time - _last!).inMicroseconds / 1000, notches = sent.abs() / notch;
    _last = time;
    if (speed == 'system') return sent;
    final fast = since <= notches * 80;
    if (since > 400) _run = 0;
    if (fast) _run += notches;
    // macOS speeds the wheel up itself.
    final more = fast && !Platform.isMacOS ? math.min(_most, 1 + _run * .3) : 1.0;
    return sent * more * (Platform.isLinux ? 1.75 : 1) * (speed == 'fast' ? 1.75 : 1);
  }

  void reset() => _run = 0;
}

/// Moves [list] for the wheel's turns, gliding. Each step is relative, so a list that puts itself
/// right on the way (a page's real height) keeps its place.
class _Wheel extends StatefulWidget {
  const _Wheel(this.list, {required this.child});
  final ScrollableState list;
  final Widget child;
  @override
  State<_Wheel> createState() => _WheelState();
}

class _WheelState extends State<_Wheel> with SingleTickerProviderStateMixin {
  /// The time in which two thirds of what's left are covered.
  static const _pace = 60.0;

  late final Ticker _ticker = createTicker(_step);
  final _speed = WheelSpeed();
  double _left = 0;
  Duration _at = Duration.zero;

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  void _stop() {
    _left = 0;
    _ticker.stop();
  }

  void _signal(PointerSignalEvent e) {
    if (e is PointerScrollInertiaCancelEvent) return _stop();
    final claims = GestureBinding.instance.pointerSignalResolver, list = widget.list;
    if (e is! PointerScrollEvent || e.kind != PointerDeviceKind.mouse || claims is! WheelClaims || !isDesktop(context)) return;
    final at = list.position;
    // A PageView moves by pages.
    if (at is PageMetrics || !at.physics.shouldAcceptUserOffset(at)) return;
    final axis = HardwareKeyboard.instance.isShiftPressed ? flipAxis(at.axis) : at.axis;
    final sent = (axis == Axis.horizontal ? e.scrollDelta.dx : e.scrollDelta.dy) * (axisDirectionIsReversed(at.axisDirection) ? -1 : 1);
    if (sent == 0 || _end(at, sent)) return;
    claims.takeOver((_) {
      if (_left * sent < 0) {
        _left = 0;
        _speed.reset();
      }
      _left += _speed.of(sent, e.timeStamp, app.settings.s('ui.wheel'));
      if (!Motion.on) {
        at.pointerScroll(_left);
        return _stop();
      }
      if (_ticker.isActive) return;
      // Whatever else was moving the list gives way.
      at.jumpTo(at.pixels);
      _at = Duration.zero;
      _ticker.start();
    });
  }

  static bool _end(ScrollPosition at, double by) => by > 0 ? at.pixels >= at.maxScrollExtent : at.pixels <= at.minScrollExtent;

  void _step(Duration now) {
    final at = widget.list.position, ms = (now - _at).inMicroseconds / 1000;
    _at = now;
    if (ms == 0) return;
    // A finger, a key or a button moves it now.
    if (at.isScrollingNotifier.value || _end(at, _left)) return _stop();
    final by = _left.abs() < 1 ? _left : _left * (1 - math.exp(-ms / _pace));
    _left -= by;
    at.pointerScroll(by);
    if (_left == 0) _stop();
  }

  @override
  Widget build(BuildContext context) => Listener(onPointerSignal: _signal, child: widget.child);
}
