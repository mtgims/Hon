// The owner's phone (375 dp wide, text at 1.25×) cut "Downloads" off in the iOS tab bar: opened
// from More, it took More's slot, sized for "More", and every slot got an equal share.
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/shell.dart';
import 'package:material_ui/material_ui.dart';

import 'favorites_test.dart' show start;

/// Labels in the tab bar narrower than their text.
List<String> cut(WidgetTester t) {
  final out = <String>[];
  final bar = find.byWidgetPredicate((w) => w.runtimeType.toString() == '_IosTabBar');
  for (final e in find.descendant(of: bar, matching: find.byType(RichText)).evaluate()) {
    final r = e.renderObject! as RenderParagraph;
    if (r.size.width + .5 < r.getMaxIntrinsicWidth(double.infinity)) out.add(r.text.toPlainText());
  }
  return out;
}

void main() {
  for (final (order, width) in [
    (['library', 'updates', 'browse', 'downloads', 'history', 'extensions', 'settings'], 375.0),
    (['home', 'library', 'updates', 'downloads', 'history', 'settings'], 375.0),
    (['home', 'feeds', 'favorites', 'downloads', 'settings'], 375.0),
    (['home', 'library', 'updates', 'downloads', 'history', 'settings'], 340.0),
  ]) {
    testWidgets('iOS tab bar at $width dp, text 1.25×: no label cut, Downloads open (${order.join(', ')})', (t) async {
      await start(t, layout: 'touch', size: Size(width, 812), style: 'ios');
      t.platformDispatcher.textScaleFactorTestValue = 1.25;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      app.settings.nav = order;
      await t.pumpWidget(const ReaderApp());
      await t.pumpAndSettle();
      expect(cut(t), isEmpty);
      nav.go('downloads');
      await t.pumpAndSettle();
      expect(find.descendant(of: find.byWidgetPredicate((w) => w.runtimeType.toString() == '_IosTabBar'), matching: find.text('Downloads')), findsOneWidget);
      expect(cut(t), isEmpty);
      expect(t.takeException(), isNull);
    });
  }
}
