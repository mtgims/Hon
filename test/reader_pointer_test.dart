import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/local_pages.dart';
import 'package:hon/core/models.dart';
import 'package:hon/ui/reader_screen.dart';
import 'package:material_ui/material_ui.dart';

import 'reading_mode_test.dart' show start;

void main() {
  late TestGesture mouse;
  bool hidden() => RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1) == SystemMouseCursors.none;

  Future<void> open(WidgetTester t) async {
    await start(t);
    t.view.physicalSize = const Size(1200, 800);
    app.settings.set('ui.layout', 'desktop');
    await t.pumpWidget(MaterialApp(
        home: ReaderScreen(Gallery(source: 'none', id: 'p', title: 'P', pages: 4), pages: [for (var i = 0; i < 4; i++) FilePage(File('/nonexistent/$i.png'))])));
    await t.pump(const Duration(milliseconds: 300));
    mouse = await t.createGesture(kind: PointerDeviceKind.mouse, pointer: 1);
    await mouse.addPointer(location: const Offset(600, 400));
    addTearDown(mouse.removePointer);
    await mouse.moveTo(const Offset(610, 400));
    await t.pump();
  }

  Future<void> rest(WidgetTester t, int ms) async {
    await t.pump(Duration(milliseconds: ms));
    await t.pump();
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 3));
  }

  testWidgets('a mouse at rest hides after two and a half seconds and shows again when it moves', (t) async {
    await open(t);
    await rest(t, 2400);
    expect(hidden(), isFalse);
    await rest(t, 200);
    expect(hidden(), isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await rest(t, 400);
    expect(hidden(), isTrue, reason: 'a page turned with a key');
    await mouse.moveTo(const Offset(610, 400));
    await t.pump();
    expect(hidden(), isTrue, reason: 'the same spot told again is no movement');
    await mouse.moveTo(const Offset(612, 400));
    await t.pump();
    expect(hidden(), isFalse);
    await close(t);
  });

  testWidgets('it stays while the bars or the settings are open, and when turned off', (t) async {
    await open(t);
    await t.sendKeyEvent(LogicalKeyboardKey.keyM);
    await rest(t, 3000);
    expect(hidden(), isFalse, reason: 'the bars are up');
    await t.tap(find.byTooltip('Reader settings'));
    await rest(t, 3000);
    await t.sendKeyEvent(LogicalKeyboardKey.keyM);
    await rest(t, 3000);
    expect(hidden(), isFalse, reason: 'the settings are beside the page');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await rest(t, 3000);
    app.settings.set('reader.hidePointer', false);
    await mouse.moveTo(const Offset(500, 420));
    await rest(t, 3000);
    expect(hidden(), isFalse);
    app.settings.set('reader.hidePointer', true);
    await mouse.moveTo(const Offset(500, 400));
    await rest(t, 3000);
    expect(hidden(), isTrue);
    await close(t);
  });
}
