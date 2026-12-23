import 'package:flutter_test/flutter_test.dart';
import 'package:hon/ui/widgets.dart';
import 'package:material_ui/material_ui.dart';

import 'touch_test.dart' show start;

void main() {
  testWidgets('of many toasts in a row only the last one stays, for its own time', (t) async {
    await start(t);
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: SizedBox())));
    final context = t.element(find.byType(SizedBox).first);
    toast(context, 'Toast 1');
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    // While the first one slides away.
    for (var i = 2; i <= 20; i++) {
      if (!context.mounted) return;
      toast(context, 'Toast $i');
      await t.pump(const Duration(milliseconds: 10));
    }
    await t.pump(const Duration(seconds: 1));
    await t.pump(const Duration(seconds: 1));
    expect(find.text('Toast 20'), findsOneWidget);
    expect(find.byType(SnackBar), findsOneWidget);
    for (var i = 0; i < 4; i++) {
      await t.pump(const Duration(seconds: 1));
    }
    expect(find.byType(SnackBar), findsNothing, reason: 'nothing was waiting behind it');
  });
}
