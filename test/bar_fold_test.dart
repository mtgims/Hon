import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/desktop.dart';
import 'package:hon/ui/shell.dart';
import 'package:material_ui/material_ui.dart';

import 'browse_test.dart' show FeedSource;
import 'favorites_test.dart' show start;
import 'short_pages_test.dart' show mainList;

// Scrolling folds the bottom bar by as much as the list moves, and the room the bar gives
// shortens the list again: a page with less than twice the bar to scroll ran out with the bar
// half folded, its icons over the gesture pill, for as long as the finger stayed down.
void main() {
  for (final extra in [20.0, 60.0, 120.0, 160.0, 200.0, 260.0, 400.0]) {
    testWidgets('the bottom bar is never left half folded under the finger (+$extra)', (t) async {
      await start(t, layout: 'touch', size: const Size(436, 600), style: 'material');
      app.settings.set('theme.animations', true);
      t.view.padding = const FakeViewPadding(top: 40, bottom: 48);
      t.view.viewPadding = const FakeViewPadding(top: 40, bottom: 48);
      for (final n in ['MangaDot', 'Comix', 'E-Hentai', 'ExHentai', 'MangaDex', 'nHentai', 'A', 'B', 'C', 'D']) {
        app.sources[n] = FeedSource(n, n);
      }
      app.settings.pinnedSources = ['MangaDot', 'Comix'];
      await t.pumpWidget(const ReaderApp());
      await t.pumpAndSettle();
      nav.go('home');
      await t.pumpAndSettle();
      final h0 = 600 + mainList(t)!.maxScrollExtent - extra;
      t.view.physicalSize = Size(436, h0);
      await t.pumpAndSettle();
      expect(mainList(t)!.maxScrollExtent, closeTo(extra, 1));

      final bar = find.byType(HidingBar).last;
      final full = t.getSize(bar).height;
      for (final step in [-3.0, -8.0]) {
        final g = await t.startGesture(Offset(200, h0 / 2));
        for (var i = 0; i < 80; i++) {
          await g.moveBy(Offset(0, step));
          await t.pump(const Duration(milliseconds: 16));
        }
        await t.pump(const Duration(milliseconds: 300));
        final held = t.getSize(bar).height;
        expect(held == 0 || (held - full).abs() < .5, isTrue, reason: 'bar $held of $full, finger down after ${step * 80}');
        await g.up();
        await t.pumpAndSettle();
        await t.dragFrom(Offset(200, h0 * 2 / 3), const Offset(0, -400));
        await t.pumpAndSettle();
        final pos = mainList(t)!;
        expect(pos.pixels, closeTo(pos.maxScrollExtent, .5), reason: 'the end is reached');
        await t.dragFrom(Offset(200, h0 / 3), const Offset(0, 800));
        await t.pumpAndSettle();
      }
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }
}
