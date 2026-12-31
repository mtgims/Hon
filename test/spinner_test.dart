import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:material_ui/material_ui.dart';

import 'library_screen_test.dart' show start;

void main() {
  for (final (name, busy) in [('ring', const Spinner(size: 14)), ('bar', const ProgressBar())]) {
    testWidgets('a turning $name asks for 30 frames a second, and none while it is off screen', (t) async {
      Widget page({required bool shown}) => MaterialApp(home: Center(child: TickerMode(enabled: shown, child: busy)));
      var drawn = 0;
      SchedulerBinding.instance.addPersistentFrameCallback((_) => drawn++);
      Future<int> frames() async {
        final before = drawn;
        for (var i = 0; i < 120; i++) {
          await t.pump(const Duration(microseconds: 8333));
        }
        return drawn - before;
      }

      await start(t);
      await t.pumpWidget(page(shown: true));
      await t.pump(const Duration(seconds: 1));
      expect(await frames(), inInclusiveRange(20, 31));
      await t.pumpWidget(page(shown: false));
      await t.pump();
      expect(await frames(), 0);
      await t.pumpWidget(page(shown: true));
      expect(await frames(), inInclusiveRange(20, 31), reason: 'it goes on once shown again');
    });
  }
}
