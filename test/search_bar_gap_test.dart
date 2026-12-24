import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:hon/ui/search_screen.dart';
import 'package:hon/ui/tokens.dart';
import 'package:material_ui/material_ui.dart';

import 'favorites_test.dart' show start;
import 'touch_test.dart' show ChapterSource;
import 'package:hon/ui/navigation.dart';

void main() {
  for (final style in ['material', 'ios']) {
    for (final scale in [1.0, 1.25, 1.5]) {
      testWidgets('$style, text $scale×: the search field and its pills are Gaps.min apart, and the pills are easy to hit', (t) async {
        await start(t, layout: 'touch', size: const Size(412, 915), style: style);
        t.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        app.sources['ch'] = ChapterSource();
        await t.pumpWidget(const ReaderApp());
        await t.pumpAndSettle();
        app.settings.nav = [...app.settings.nav, 'search'];
        await t.pump();
        nav.go('search');
        await t.pumpAndSettle();
        final field = t.getRect(find.descendant(of: find.byType(SearchScreen), matching: find.byType(InputDecorator)).first);
        // Large text can leave the first pill past the row's edge until it's scrolled to.
        await t.ensureVisible(find.byType(PillButton, skipOffstage: false).first);
        await t.pumpAndSettle();
        final pill = find.byType(PillButton).first;
        final drawn = t.getRect(find.descendant(of: pill, matching: find.byType(Material)).first);
        expect(drawn.top - field.bottom, moreOrLessEquals(Gaps.min, epsilon: .5));
        expect(t.getRect(pill).height, greaterThanOrEqualTo(style == 'ios' ? 44 : 48));
        expect(t.takeException(), isNull);
      });
    }
  }
}
