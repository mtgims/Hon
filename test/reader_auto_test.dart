// Auto-advance in continuous mode, a finger on a zoomed strip, and the reader's settings on computers.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/local_pages.dart';
import 'package:hon/core/models.dart';
import 'package:hon/ui/reader_screen.dart';
import 'package:hon/ui/widgets.dart' show fileSizes;
import 'package:flutter/services.dart';
import 'package:hon/ui/kit/kit.dart' show SidePanel;
import 'package:material_ui/material_ui.dart';

import 'reader_double_tap_test.dart' show calm, doubleTap, middle;
import 'reading_mode_test.dart' show start;

/// Six pages as wide as the screen and one and a half times as tall. [slow] hasn't come yet.
Widget reader({int? slow}) {
  final files = [for (var i = 0; i < 6; i++) File('/nonexistent/auto-$slow-$i.png')];
  for (final (i, f) in files.indexed) {
    if (i != slow) fileSizes[FileImage(f)] = const Size(1000, 1500);
  }
  return MaterialApp(home: ReaderScreen(Gallery(source: 'none', id: 'auto$slow', title: 'Reading', pages: 6), pages: [for (final f in files) FilePage(f)]));
}

ScrollPosition strip(WidgetTester t) => t.state<ScrollableState>(find.byType(Scrollable).first).position;

Future<void> frames(WidgetTester t, double seconds) async {
  for (var i = 0; i < seconds * 50; i++) {
    await t.pump(const Duration(milliseconds: 20));
  }
}

final playing = find.byIcon(Icons.pause), stopped = find.byIcon(Icons.play_arrow);

void main() {
  Future<void> open(WidgetTester t, {int? slow, Map<String, Object> set = const {}}) async {
    await start(t);
    t.view.physicalSize = const Size(400, 800);
    t.view.devicePixelRatio = 1;
    app.settings
      ..set('theme.motion', 'on')
      ..set('reader.mode', 'webtoon');
    set.forEach(app.settings.set);
    await t.pumpWidget(reader(slow: slow));
    await calm(t);
  }

  Future<void> play(WidgetTester t) async {
    await t.tapAt(const Offset(200, 400));
    await calm(t);
    await t.tap(stopped);
    await t.pump();
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 1));
  }

  // 85% of an 800 px screen every 5 seconds: 136 px a second.
  testWidgets('it scrolls steadily, as far in all as its steps went, and follows the seconds set', (t) async {
    await open(t);
    await play(t);
    await t.pump(const Duration(milliseconds: 20));
    final from = strip(t).pixels;
    var last = from;
    for (var i = 0; i < 100; i++) {
      await t.pump(const Duration(milliseconds: 20));
      expect(strip(t).pixels - last, closeTo(2.72, .01));
      last = strip(t).pixels;
    }
    expect(last - from, closeTo(272, 1));
    app.settings.set('reader.autoSeconds', 10.0);
    await t.pump();
    final slower = strip(t).pixels;
    await frames(t, 1);
    expect(strip(t).pixels - slower, closeTo(68, 3));
    await close(t);
  });

  testWidgets('it waits for a finger, the bars and a panel, and goes on after them', (t) async {
    await open(t);
    await play(t);
    await frames(t, 1);
    Future<void> waits(String why, bool still) async {
      final at = strip(t).pixels;
      await frames(t, 1);
      expect(strip(t).pixels - at, still ? 0 : closeTo(136, 6), reason: why);
    }

    await waits('nothing in the way', false);
    final finger = await t.startGesture(const Offset(200, 300));
    await waits('a finger is down', true);
    await finger.up();
    await calm(t);
    await waits('the tap brought the bars', true);
    await t.tap(find.byTooltip('Reader settings'));
    await calm(t);
    await waits('the settings are open', true);
    Navigator.of(t.element(find.byType(ReaderScreen))).pop();
    await calm(t);
    await t.tapAt(const Offset(200, 400));
    await calm(t);
    await waits('the bars are gone', false);
    await close(t);
  });

  testWidgets("it stops short of a page that isn't there yet, and passes one that can't be loaded", (t) async {
    await open(t, slow: 2);
    await play(t);
    await frames(t, 10);
    // Two pages of 600 above it, and a screen of 800.
    expect(strip(t).pixels, closeTo(400, 3));
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await frames(t, 2);
    expect(strip(t).pixels, greaterThan(600));
    await close(t);
  });

  testWidgets('at the end it stops and shows the bars', (t) async {
    await open(t, set: {'reader.autoSeconds': 1.0});
    await play(t);
    await calm(t);
    expect(find.text('Reading'), findsNothing);
    await frames(t, 6);
    expect(strip(t).pixels, 2800);
    expect(find.text('Reading'), findsOneWidget);
    expect(stopped, findsOneWidget);
    await close(t);
  });

  for (final (name, value) in [('theme.motion', 'off'), ('reader.autoSmooth', false)]) {
    testWidgets('with $name $value it moves in steps', (t) async {
      await open(t, set: {name: value});
      await play(t);
      await frames(t, 4.5);
      expect(strip(t).pixels, 0);
      await frames(t, 1.5);
      expect(strip(t).pixels, 680);
      await close(t);
    });
  }

  for (final steady in [true, false]) {
    testWidgets('a zoomed strip ${steady ? 'stays put sideways' : 'follows every wobble'} while a finger scrolls it', (t) async {
      await open(t, set: {'reader.stripSteady': steady});
      await doubleTap(t, middle);
      await calm(t);
      await t.pump(const Duration(seconds: 1));
      final page = find.byWidgetPredicate((w) => w.key is ValueKey<String> && RegExp(r'#\d-0$').hasMatch((w.key! as ValueKey<String>).value));
      double left() => t.getRect(page.first).left;
      Future<void> drag(Offset by) async {
        final f = await t.startGesture(const Offset(200, 600));
        for (var i = 0; i < 10; i++) {
          await f.moveBy(by / 10);
          await t.pump(const Duration(milliseconds: 16));
        }
        await f.up();
        await t.pump(const Duration(seconds: 2));
      }

      var at = left();
      final down = strip(t).pixels;
      await drag(const Offset(50, -500));
      expect(left() - at, closeTo(steady ? 0 : 50, .01));
      expect(strip(t).pixels, greaterThan(down + 400));
      at = left();
      await drag(const Offset(-200, -200));
      expect(left() - at, closeTo(-200, .01), reason: 'a diagonal drag');
      at = left();
      await drag(const Offset(100, 0));
      expect(left() - at, closeTo(100, .01), reason: 'a drag sideways');
      await close(t);
    });
  }

  for (final width in [640.0, 1400.0]) {
    testWidgets("the reader's settings open from its bar on computers, $width px wide", (t) async {
      await start(t);
      t.view.physicalSize = Size(width, 900);
      t.view.devicePixelRatio = 1;
      app.settings
        ..set('ui.layout', 'desktop')
        ..set('reader.mode', 'webtoon');
      await t.pumpWidget(reader());
      await calm(t);
      await t.tapAt(Offset(width / 2, 450));
      await calm(t);
      await t.tap(find.byTooltip('Reader settings'));
      await calm(t);
      expect(t.takeException(), isNull);
      expect(find.text('Reader settings'), findsOneWidget);
      expect(find.text('This title'), findsOneWidget);
      expect(find.byType(BottomSheet), findsNothing);
      expect(t.getRect(find.byType(Scrollable).first).width, width, reason: 'over the page, which stays as it is');
      final panel = t.getRect(find.byType(SidePanel)), button = t.getRect(find.byTooltip('Reader settings'));
      expect((panel.left, panel.right), (width - 340, width));
      expect(panel.top, greaterThanOrEqualTo(button.bottom), reason: 'the button that closes it stays in sight');
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await calm(t);
      expect(find.byType(SidePanel), findsNothing);
      expect(find.byType(ReaderScreen), findsOneWidget, reason: 'Escape closed only the panel');
      await close(t);
    });
  }
}
