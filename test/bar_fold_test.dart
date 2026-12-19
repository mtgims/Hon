import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:material_ui/material_ui.dart';

import 'browse_test.dart' show FeedSource;
import 'favorites_test.dart' show start;
import 'short_pages_test.dart' show mainList;
import 'package:hon/ui/navigation.dart';

// Pages a little taller than the screen, where the room left for the bar at the end is most of
// what there is to scroll.
void main() {
  for (final extra in [20.0, 60.0, 120.0, 160.0, 200.0, 260.0, 400.0]) {
    testWidgets('the bottom bar is never left half folded and the end is reached (+$extra)', (t) async {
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
      // Twice: the list builds its rows as they come on screen, so its length is a guess until
      // they all have.
      var h0 = 600.0;
      for (var i = 0; i < 2; i++) {
        h0 += mainList(t)!.maxScrollExtent - extra;
        t.view.physicalSize = Size(436, h0);
        await t.pumpAndSettle();
      }
      expect(mainList(t)!.maxScrollExtent, closeTo(extra, 1));

      final bar = find.byType(HidingBar).last;
      final full = t.getSize(bar).height;
      for (final step in [-3.0, -8.0]) {
        final g = await t.startGesture(Offset(200, h0 / 2));
        for (var i = 0; i < 80; i++) {
          await g.moveBy(Offset(0, step));
          await t.pump(const Duration(milliseconds: 16));
        }
        await g.up();
        await t.pumpAndSettle();
        final left = t.getSize(bar).height;
        expect(left == 0 || (left - full).abs() < .5, isTrue, reason: 'bar $left of $full after ${step * 80}');
        await t.dragFrom(Offset(200, h0 * 2 / 3), const Offset(0, -400));
        await t.pumpAndSettle();
        final pos = mainList(t)!;
        expect(pos.pixels, closeTo(pos.maxScrollExtent, .5), reason: 'the end is reached');
        expect(t.getSize(bar).height, closeTo(full, .5), reason: 'the bar is back at the end');
        await t.dragFrom(Offset(200, h0 / 3), const Offset(0, 800));
        await t.pumpAndSettle();
      }
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }
}
