import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/ui/reader_screen.dart';
import 'package:material_ui/material_ui.dart';

import 'reader_jump_test.dart' show open;

void main() {
  final slider = find.byType(Slider);
  Future<void> settle(WidgetTester t) => t.pump(const Duration(milliseconds: 700));

  Future<void> bars(WidgetTester t) async {
    await t.tapAt(t.getCenter(find.byType(ReaderScreen)));
    await settle(t);
    await settle(t);
    expect(slider, findsOneWidget);
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t);
  }

  for (final mode in ['ltr', 'webtoon']) {
    testWidgets('reading on by touch takes the bars away ($mode)', (t) async {
      await open(t, mode: mode, layout: 'touch');
      for (final on in [
        () => t.drag(find.byType(ReaderScreen), mode == 'ltr' ? const Offset(-300, 0) : const Offset(0, -120)),
        () => t.tapAt(t.getSize(find.byType(ReaderScreen)).centerRight(const Offset(-20, 0))),
      ]) {
        await bars(t);
        await on();
        await settle(t);
        await settle(t);
        expect(slider, findsNothing);
      }
      await close(t);
    });

    testWidgets('and with the wheel or a key, unless turned off; the slider keeps them ($mode)', (t) async {
      await open(t, mode: mode);
      final wheel = TestPointer(7, PointerDeviceKind.mouse)..hover(t.getCenter(find.byType(ReaderScreen)));
      Future<void> roll() => t.sendEventToBinding(wheel.scroll(const Offset(0, 60)));
      await bars(t);
      await t.tapAt(t.getCenter(slider));
      await settle(t);
      expect(slider, findsOneWidget);
      await roll();
      await settle(t);
      expect(slider, findsNothing);
      await bars(t);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await settle(t);
      expect(slider, findsNothing);
      app.settings.set('reader.barsGo', false);
      await bars(t);
      await roll();
      await settle(t);
      expect(slider, findsOneWidget);
      await close(t);
    });
  }
}
