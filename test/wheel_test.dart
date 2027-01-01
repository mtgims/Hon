import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/platform/wheel_claims.dart';
import 'package:hon/ui/wheel.dart';
import 'package:material_ui/material_ui.dart';

import 'favorites_test.dart' show start;

class _Binding extends AutomatedTestWidgetsFlutterBinding {
  final _wheel = WheelClaims();
  @override
  WheelClaims get pointerSignalResolver => _wheel;
}

void main() {
  _Binding();
  var now = Duration.zero;
  final one = WheelSpeed.notch;

  Future<void> turn(WidgetTester t, {int notches = 1, int every = 20, bool back = false, Offset at = const Offset(400, 300)}) async {
    for (var i = 0; i < notches; i++) {
      now += Duration(milliseconds: every);
      await t.sendEventToBinding(PointerScrollEvent(timeStamp: now, position: at, kind: PointerDeviceKind.mouse, scrollDelta: Offset(0, back ? -one : one)));
      await t.pump(Duration(milliseconds: every));
    }
  }

  Future<ScrollController> list(WidgetTester t, {Widget Function(int i)? row, String wheel = 'normal', String motion = 'on', String layout = 'desktop'}) async {
    now += const Duration(seconds: 5);
    await start(t, layout: layout, size: const Size(800, 600));
    app.settings
      ..set('theme.motion', motion)
      ..set('ui.wheel', wheel);
    final c = ScrollController();
    addTearDown(c.dispose);
    await t.pumpWidget(MaterialApp(
        scrollBehavior: const HonScroll(),
        home: Scaffold(body: ListView.builder(controller: c, itemExtent: 40, itemCount: 3600, itemBuilder: (_, i) => row?.call(i) ?? Text('$i')))));
    return c;
  }

  testWidgets('a wheel turned fast goes much further than the same turns done slowly', (t) async {
    final c = await list(t);
    await turn(t, notches: 10, every: 200);
    await t.pumpAndSettle();
    final slow = c.offset;
    expect(slow, inInclusiveRange(530, 1100));
    await turn(t, notches: 1, every: 1000);
    await t.pumpAndSettle();
    final from = c.offset;
    await turn(t, notches: 10, every: 20);
    await t.pumpAndSettle();
    expect(c.offset - from, greaterThan(slow * 2.5));
  }, variant: const TargetPlatformVariant({TargetPlatform.linux}));

  testWidgets('a long list is crossed in a few seconds of turning the wheel', (t) async {
    final c = await list(t);
    for (var flick = 0; flick < 20; flick++) {
      await turn(t, notches: 8, every: 20);
      await t.pump(const Duration(milliseconds: 200));
    }
    await t.pumpAndSettle();
    expect(c.offset, greaterThan(50000));
  });

  testWidgets('a notch glides there, and turning back leaves what was left of the way', (t) async {
    final c = await list(t);
    await turn(t, every: 16);
    final first = c.offset;
    await t.pump(const Duration(milliseconds: 16));
    expect(c.offset, greaterThan(first));
    await t.pumpAndSettle();
    expect(c.offset, greaterThan(first * 1.5));
    await turn(t, notches: 10, every: 20);
    final top = c.offset;
    await turn(t, back: true, every: 20);
    await t.pump(const Duration(milliseconds: 20));
    expect(c.offset, lessThan(top));
  });

  testWidgets('a button that scrolls the list takes over from the wheel', (t) async {
    final c = await list(t);
    await turn(t, notches: 10);
    c.animateTo(0, duration: const Duration(milliseconds: 100), curve: Curves.linear);
    await t.pumpAndSettle();
    expect(c.offset, 0);
  });

  testWidgets('with animations off the list is there at once', (t) async {
    final c = await list(t, motion: 'off');
    await turn(t);
    final at = c.offset;
    expect(at, greaterThanOrEqualTo(one));
    await t.pump(const Duration(seconds: 1));
    expect(c.offset, at);
  });

  testWidgets('following the system, a notch is what the system sent, however fast', (t) async {
    final c = await list(t, wheel: 'system');
    await turn(t, notches: 10);
    await t.pumpAndSettle();
    expect(c.offset, closeTo(one * 10, .01));
  });

  testWidgets('a list inside another moves first, then the one around it', (t) async {
    final inner = ScrollController();
    addTearDown(inner.dispose);
    final c = await list(t, row: (i) => i == 7 ? ListView(controller: inner, children: const [SizedBox(height: 100)]) : Text('$i'));
    await turn(t);
    await t.pumpAndSettle();
    expect((inner.offset, c.offset), (60, 0));
    await turn(t, every: 1000);
    await t.pumpAndSettle();
    expect(c.offset, greaterThan(0));
  });

  testWidgets('what uses the wheel for itself inside a list keeps it', (t) async {
    var mine = 0;
    final c = await list(t, row: (i) => Listener(
        behavior: HitTestBehavior.opaque, onPointerSignal: (e) => GestureBinding.instance.pointerSignalResolver.register(e, (_) => mine++), child: Text('$i')));
    await turn(t, notches: 3);
    await t.pumpAndSettle();
    expect((mine, c.offset), (3, 0));
  });

  testWidgets('Shift and the wheel leave a list that goes up and down where it is', (t) async {
    final c = await list(t);
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await turn(t, notches: 3);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.pumpAndSettle();
    expect(c.offset, 0);
  });
}
