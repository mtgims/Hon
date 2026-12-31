import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/reading_mode.dart';
import 'package:hon/ui/reader_screen.dart';
import 'package:hon/ui/settings_screen.dart' show OptTile;
import 'package:material_ui/material_ui.dart';

import 'reader_end_test.dart' show first;
import 'reader_jump_test.dart' show open;

void main() {
  Future<void> settle(WidgetTester t) => t.pump(const Duration(milliseconds: 700));
  Finder own(String key) => find.byKey(ValueKey('own $key'));

  for (final layout in ['desktop', 'touch']) {
    testWidgets('the reader\'s settings start with the title\'s own, and leave out what does nothing in its mode ($layout)', (t) async {
      await open(t, mode: 'rtl', layout: layout);
      await t.tapAt(t.getCenter(find.byType(ReaderScreen)));
      await settle(t);
      await t.tap(find.byTooltip('Reader settings').hitTestable());
      await settle(t);
      await settle(t);
      expect(find.descendant(of: own('reader.mode'), matching: find.text('Right to left')), findsOneWidget);
      expect(own('reader.fit'), findsOneWidget);
      final general = app.settings.s('reader.mode');

      t.widget<OptTile>(own('reader.mode')).own!.$2('webtoon');
      await settle(t);
      await settle(t);
      expect(app.settings.modeFor(first), 'webtoon');
      expect(app.settings.s('reader.mode'), general, reason: 'the others keep theirs');
      expect(find.descendant(of: own('reader.mode'), matching: find.text('Continuous scroll')), findsOneWidget);
      expect(find.text('Page fit'), findsNothing);
      expect(find.text('Two pages side by side'), findsNothing);
      await t.pumpWidget(const SizedBox());
      await settle(t);
    });
  }
}
