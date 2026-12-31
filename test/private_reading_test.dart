// Private reading, from History to the reader.
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/ui/history_screen.dart';
import 'package:material_ui/material_ui.dart';

import 'reading_mode_test.dart' show start;
import 'touch_test.dart' show reader;

void main() {
  testWidgets("turned on in History, History and the reader say so, and pages turned are not kept", (t) async {
    await start(t);
    await t.pumpWidget(const MaterialApp(home: HistoryScreen()));
    await t.pump();
    Future<void> toggle() async {
      final at = t.getRect(find.byTooltip('Private reading'));
      await t.tap(find.byTooltip('Private reading'));
      await t.pump(const Duration(milliseconds: 500));
      expect(find.text(app.settings.private ? 'Private reading is on until Hon closes' : 'Private reading is off'), findsOneWidget);
      expect(t.getRect(find.byTooltip('Private reading')), at);
    }

    await toggle();
    expect(find.text('Private reading is on'), findsOneWidget);

    await t.pumpWidget(reader());
    await t.pump();
    await t.tapAt(const Offset(350, 400));
    await t.pump(const Duration(seconds: 1));
    await t.tapAt(const Offset(187, 400));
    await t.pump(const Duration(seconds: 1));
    expect(find.byTooltip('Private reading'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 16));
    expect(app.history.latest, isEmpty);

    await t.pumpWidget(const MaterialApp(home: HistoryScreen()));
    await t.pump();
    await toggle();
    expect(find.text('Private reading is on'), findsNothing);
    await t.pumpWidget(reader());
    await t.pump();
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 16));
    expect(app.history.latest, hasLength(1));
  });
}
