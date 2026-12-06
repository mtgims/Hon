import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/blacklist.dart';
import 'package:hon/main.dart';
import 'package:material_ui/material_ui.dart';

import 'favorites_test.dart' show start;
import 'short_pages_test.dart' show mainList, open;

void main() {
  for (final (size, style) in const [(Size(390, 844), 'material'), (Size(390, 844), 'ios'), (Size(1024, 1366), 'ios')]) {
    testWidgets('$style ${size.width.toInt()}px: a floating button folds its label with the finger, and unfolds at the top', (t) async {
      await start(t, layout: 'touch', size: size, style: style);
      app.settings
        ..set('ui.hideBars', false)
        ..rules = [for (var i = 0; i < 40; i++) BlRule(pattern: 'tag $i')];
      await t.pumpWidget(const ReaderApp());
      await open('blacklist');
      await t.pumpAndSettle();
      final fab = find.widgetWithIcon(FloatingActionButton, Icons.add);
      final label = find.descendant(of: fab, matching: find.text('New rule'));
      final full = t.getSize(fab);
      expect(full.width, greaterThan(full.height + 40));

      final list = mainList(t)!;
      list.jumpTo(36);
      await t.pump();
      final half = t.getSize(fab).width;
      expect(half, lessThan(full.width));
      expect(half, greaterThan(full.height), reason: 'it follows the offset, it does not snap');

      list.jumpTo(400);
      await t.pump();
      expect(t.getSize(fab).width, moreOrLessEquals(full.height, epsilon: .5), reason: 'only the icon, as wide as tall');
      expect(t.getSize(find.ancestor(of: label, matching: find.byType(ClipRect)).first).width, 0);
      await t.tap(fab);
      await t.pumpAndSettle();
      expect(find.text('Pattern'), findsWidgets, reason: 'still the same button');
      Navigator.of(t.element(find.text('Pattern').first)).pop();
      await t.pumpAndSettle();
      list.jumpTo(0);
      await t.pump();
      expect(t.getSize(fab), full);

      // A list built again from its top (another folder, a setting) brings the label back.
      list.jumpTo(400);
      await t.pump();
      app.settings.set('theme.density', true);
      await t.pumpAndSettle();
      expect(t.getSize(fab).width, mainList(t)!.pixels == 0 ? greaterThan(full.width - 20) : lessThan(full.width));
      app.settings.set('theme.density', false);
      await t.pumpAndSettle();
      mainList(t)!.jumpTo(0);
      await t.pump();

      app.settings.set('ui.fabFold', false);
      await t.pump();
      mainList(t)!.jumpTo(400);
      await t.pump();
      expect(t.getSize(fab), full, reason: 'turned off, it keeps its label');
    });
  }
}
