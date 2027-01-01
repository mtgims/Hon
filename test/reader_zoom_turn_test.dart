// Turning the page while it's bigger than the screen: zoomed in, or in a fit that runs over it.
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:material_ui/material_ui.dart';

import 'reader_whole_page_test.dart' show load, open;

// As wide as the 375 × 834 screen, 375 × 750: 42 empty above and below. Tall enough to count as
// manhwa, which `open` has read left to right.
const page = (400, 800);

TransformationController view(WidgetTester t) =>
    t.widget<InteractiveViewer>(find.byType(InteractiveViewer).hitTestable().first).transformationController!;
double scale(WidgetTester t) => view(t).value.getMaxScaleOnAxis();
Offset at(WidgetTester t) => Offset(view(t).value.getTranslation().x, view(t).value.getTranslation().y);

/// Zoomed to 2.5 around the tap, as a double-tap does.
Future<void> zoomIn(WidgetTester t) async {
  await t.tapAt(const Offset(187.5, 417));
  await t.pump(const Duration(milliseconds: 80));
  await t.tapAt(const Offset(187.5, 417));
  await load(t);
  expect(scale(t), closeTo(2.5, .01));
}

Future<void> swipe(WidgetTester t, Offset by) async {
  await t.flingFrom(const Offset(187.5, 417) - by / 2, by, 1500);
  await load(t);
  await load(t);
}

/// Slowly, so nothing glides on after the finger lifts.
Future<void> drag(WidgetTester t, Offset by, {int steps = 20}) async {
  final f = await t.startGesture(const Offset(187.5, 417) - by / 2);
  for (var i = 0; i < steps; i++) {
    await f.moveBy(by / steps.toDouble());
    await t.pump(const Duration(milliseconds: 40));
  }
  await t.pump(const Duration(milliseconds: 300));
  await f.up();
  await load(t);
}

/// From the middle to the edge, in as many drags as it takes: one more would turn the page.
Future<void> toEdge(WidgetTester t, double by, {int drags = 2}) async {
  for (var i = 0; i < drags; i++) {
    await drag(t, Offset(by, 0));
  }
}

void main() {
  for (final mode in ['ltr', 'rtl', 'vertical']) {
    testWidgets('a flick too quick to tell from a pan turns the page ($mode)', (t) async {
      await open(t, [page, page, page]);
      app.settings.set('reader.mode', mode);
      app.settings.set('reader.modeStrip', mode);
      await load(t);
      final by = switch (mode) { 'ltr' => const Offset(-60, 0), 'rtl' => const Offset(60, 0), _ => const Offset(0, -60) };
      // Its first move is already further than either needs.
      final f = await t.startGesture(const Offset(187.5, 417) - by * 2);
      for (var i = 1; i <= 4; i++) {
        await f.moveBy(by, timeStamp: Duration(milliseconds: 8 * i));
      }
      await f.up(timeStamp: const Duration(milliseconds: 40));
      await load(t);
      await load(t);
      expect(find.text('2 / 3'), findsOneWidget);
    });
  }

  testWidgets('a zoomed page turns by one more swipe at its edge, and the next one keeps the zoom', (t) async {
    await open(t, [page, page, page]);
    await zoomIn(t);
    await drag(t, const Offset(-150, 0));
    expect(find.text('1 / 3'), findsOneWidget, reason: 'moving around the page never turns it');
    // 2.5 × 375 = 937.5 wide: 562.5 of it off the screen. All in one go from the middle stops at the edge.
    await swipe(t, const Offset(-340, 0));
    expect(at(t).dx, closeTo(-562.5, 1));
    expect(find.text('1 / 3'), findsOneWidget, reason: 'this swipe started inside the page');
    await swipe(t, const Offset(-300, 0));
    expect(find.text('2 / 3'), findsOneWidget);
    expect(scale(t), closeTo(2.5, .01));
    // The picture's top left: the 42 above it, times 2.5, stay off the screen.
    expect(at(t).dx, closeTo(0, 1));
    expect(at(t).dy, closeTo(-105, 1));
    await swipe(t, const Offset(300, 0));
    expect(find.text('1 / 3'), findsOneWidget);
    expect(at(t).dx, closeTo(-562.5, 1), reason: 'a page gone back to opens at its end');
    expect(at(t).dy, closeTo(834 - 2.5 * 792, 1));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a zoomed page follows the finger past its edge, and goes back when let go early', (t) async {
    await open(t, [page, page]);
    await zoomIn(t);
    await toEdge(t, -300);
    final pages = t.state<ScrollableState>(find.descendant(of: find.byType(PageView), matching: find.byType(Scrollable)).first).position;
    final f = await t.startGesture(const Offset(300, 417));
    for (var i = 0; i < 15; i++) {
      await f.moveBy(const Offset(-10, 0));
      await t.pump(const Duration(milliseconds: 40));
    }
    final pulled = pages.pixels;
    expect(pulled, inInclusiveRange(80, 150));
    await t.pump(const Duration(milliseconds: 500));
    expect(pages.pixels, pulled, reason: 'a resting finger holds it');
    await f.up();
    await load(t);
    await load(t);
    expect(pages.pixels, 0);
    expect(find.text('1 / 2'), findsOneWidget);
    expect(scale(t), closeTo(2.5, .01));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('right to left, a zoomed page turns the other way and the next starts at its right', (t) async {
    await open(t, [page, page], settings: {'reader.mode': 'rtl', 'reader.modeStrip': 'rtl'});
    await zoomIn(t);
    await toEdge(t, 300);
    await swipe(t, const Offset(300, 0));
    expect(find.text('2 / 2'), findsOneWidget);
    expect(at(t).dx, closeTo(-562.5, 1));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('with the zoom not kept, the next page opens whole and swipes again', (t) async {
    await open(t, [page, page, page], settings: {'reader.keepZoom': false});
    await zoomIn(t);
    await toEdge(t, -300);
    await swipe(t, const Offset(-300, 0));
    expect(find.text('2 / 3'), findsOneWidget);
    expect(scale(t), 1);
    await swipe(t, const Offset(-300, 0));
    expect(find.text('3 / 3'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('two fingers on a zoomed page never turn it', (t) async {
    await open(t, [page, page]);
    await zoomIn(t);
    await toEdge(t, -300);
    final a = await t.startGesture(const Offset(300, 350), pointer: 7), b = await t.startGesture(const Offset(300, 480), pointer: 8);
    for (var i = 0; i < 20; i++) {
      await a.moveBy(const Offset(-12, 0));
      await b.moveBy(const Offset(-12, 0));
      await t.pump(const Duration(milliseconds: 16));
    }
    await a.up();
    await b.up();
    await load(t);
    expect(find.text('1 / 2'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a page wider than the screen turns by a swipe at its edge', (t) async {
    await open(t, [(1200, 600), (400, 800)], settings: {'reader.fit': 'height'});
    await toEdge(t, -340, drags: 4);
    await swipe(t, const Offset(-340, 0));
    await swipe(t, const Offset(-300, 0));
    expect(find.text('2 / 2'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Next shows the rest of a zoomed page before turning it', (t) async {
    await open(t, [page, page], settings: {'ui.layout': 'desktop'});
    Future<void> next() async {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await load(t);
    }

    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    for (var i = 0; i < 4; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.equal);
      await load(t);
    }
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await load(t);
    final from = at(t);
    await next();
    expect(find.text('1 / 2'), findsOneWidget);
    expect(at(t).dy, lessThan(from.dy));
    for (var i = 0; i < 12 && find.text('1 / 2').evaluate().isNotEmpty; i++) {
      await next();
    }
    expect(find.text('2 / 2'), findsOneWidget);
    expect(scale(t), closeTo(2.44, .01), reason: '1.25 four times');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('after a zoomed page is turned by a key, the wheel still works', (t) async {
    await open(t, [page, page, page], settings: {'ui.layout': 'desktop', 'reader.keepZoom': false, 'reader.wholePage': false});
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.equal);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await load(t);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await load(t);
    expect(find.text('2 / 3'), findsOneWidget);
    final mouse = TestPointer(1, PointerDeviceKind.mouse);
    await t.sendEventToBinding(mouse.hover(const Offset(187, 400)));
    await t.sendEventToBinding(mouse.scroll(const Offset(0, 100)));
    await load(t);
    expect(find.text('3 / 3'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
}
