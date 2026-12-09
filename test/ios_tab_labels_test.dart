// The owner saw "Downloads" cut off in the iOS tab bar on their phone (375 dp wide, text at
// 1.25×). Not reproduced here yet; this keeps those sizes whole.
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/main.dart';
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
  for (final (nav, width) in [
    (['home', 'library', 'updates', 'downloads', 'history', 'settings'], 375.0),
    (['home', 'feeds', 'favorites', 'downloads', 'settings'], 375.0),
    (['home', 'library', 'updates', 'downloads', 'history', 'settings'], 340.0),
  ]) {
    testWidgets('iOS tab bar at $width dp, text 1.25×: no label cut (${nav.join(', ')})', (t) async {
      await start(t, layout: 'touch', size: Size(width, 812), style: 'ios');
      t.platformDispatcher.textScaleFactorTestValue = 1.25;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      app.settings.nav = nav;
      await t.pumpWidget(const ReaderApp());
      await t.pumpAndSettle();
      expect(cut(t), isEmpty);
      expect(t.takeException(), isNull);
    });
  }
}
