// Private reading, from History's menu to the reader.
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/ui/history_screen.dart';
import 'package:material_ui/material_ui.dart';

import 'reading_mode_test.dart' show start;
import 'touch_test.dart' show reader;

void main() {
  testWidgets('a computer shows it as a button that turns it off', (t) async {
    await start(t);
    t.view.physicalSize = const Size(1400, 900);
    app.settings
      ..set('ui.layout', 'desktop')
      ..private = true;
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: HistoryScreen())));
    await t.pump();
    expect(find.text('Turn off private reading'), findsOneWidget);
    await t.tap(find.text('Turn off private reading'));
    await t.pump();
    expect(app.settings.private, isFalse);
    expect(find.text('Turn off private reading'), findsNothing);
  });

  testWidgets("turned on in History's menu, History and the reader say so, and pages turned are not kept", (t) async {
    await start(t);
    await t.pumpWidget(const MaterialApp(home: HistoryScreen()));
    await t.pump();
    Future<void> toggle() async {
      await t.tap(find.byTooltip('More'));
      await t.pumpAndSettle();
      expect(find.text('Until Hon closes'), app.settings.private ? findsNothing : findsOneWidget);
      await t.tap(find.text('Private reading'));
      await t.pumpAndSettle();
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
