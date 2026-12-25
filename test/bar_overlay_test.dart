import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/blacklist.dart';
import 'package:hon/core/downloads.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/browse.dart' show SearchLauncher;
import 'package:hon/ui/kit/kit.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'browse_test.dart' show FeedSource;
import 'favorites_test.dart' show start;
import 'scroll_header_test.dart' show openFavorites;
import 'short_pages_test.dart' show mainList, open, pages;
import 'package:hon/ui/navigation.dart';

Finder get shellBar => find.byType(HidingBar).last;

Future<void> toEnd(WidgetTester t, double h) async {
  final start = mainList(t)!;
  if (start.maxScrollExtent > 1500) {
    start.jumpTo(start.maxScrollExtent - 1000);
    await t.pumpAndSettle();
  }
  for (var i = 0; i < 12; i++) {
    final pos = mainList(t)!;
    if (pos.pixels >= pos.maxScrollExtent - .5) break;
    await t.dragFrom(Offset(195, h * .7), const Offset(0, -400));
    await t.pumpAndSettle();
  }
}

/// Bottom of the lowest text the main list shows.
double lowestText(WidgetTester t, double screen) {
  final list = mainList(t)!;
  var lowest = 0.0;
  void visit(RenderObject r) {
    if (r is RenderParagraph && r.attached && r.hasSize) {
      final rect = MatrixUtils.transformRect(r.getTransformTo(null), Offset.zero & r.size);
      if (rect.top < screen && rect.height > 0 && rect.bottom > lowest) lowest = rect.bottom;
    }
    r.visitChildren(visit);
  }
  list.context.notificationContext!.findRenderObject()!.visitChildren(visit);
  return lowest;
}

void main() {
  testWidgets('the page keeps its size while the bottom bar folds', (t) async {
    await openFavorites(t, size: const Size(390, 844), style: 'material');
    t.view.padding = const FakeViewPadding(top: 40, bottom: 48);
    t.view.viewPadding = const FakeViewPadding(top: 40, bottom: 48);
    await t.pumpAndSettle();
    final list = mainList(t)!;
    final before = list.viewportDimension;
    final g = await t.startGesture(const Offset(195, 500));
    final sizes = <double>{};
    for (var i = 0; i < 40; i++) {
      await g.moveBy(const Offset(0, -6));
      await t.pump(const Duration(milliseconds: 16));
      sizes.add(mainList(t)!.viewportDimension);
    }
    await g.up();
    await t.pumpAndSettle();
    expect(nav.bars.hidden, 1, reason: 'the bar folded');
    expect(sizes, {before});
    await t.pumpWidget(const SizedBox());
  });

  for (final style in ['material', 'ios']) {
    testWidgets('the bar comes back as the end of a long list comes in: $style', (t) async {
      await openFavorites(t, size: const Size(390, 844), style: style);
      t.view.padding = const FakeViewPadding(top: 40, bottom: 48);
      t.view.viewPadding = const FakeViewPadding(top: 40, bottom: 48);
      await t.pumpAndSettle();
      await t.dragFrom(const Offset(195, 600), const Offset(0, -300));
      await t.pumpAndSettle();
      expect(nav.bars.hidden, 1);
      final pos = mainList(t)!;
      final room = BarRoom.of(t.element(find.byType(Scrollable).first));
      expect(room, greaterThan(48));
      // Scrolled by hand to just short of the end: the bar has come up as far as the end came in.
      pos.jumpTo(pos.maxScrollExtent - room - 100);
      await t.pump();
      final g = await t.startGesture(const Offset(195, 600));
      for (var i = 0; i < 25; i++) {
        await g.moveBy(const Offset(0, -6));
        await t.pump(const Duration(milliseconds: 16));
      }
      final left = pos.maxScrollExtent - pos.pixels;
      expect(nav.bars.hidden, closeTo((left / room).clamp(0, 1), .02), reason: '$left px from the end');
      await g.up();
      await t.pumpAndSettle();
      expect(nav.bars.hidden, 0, reason: 'never left half folded');
      await toEnd(t, 844);
      expect(nav.bars.hidden, 0);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('at the end of every page its last line is clear of the bar: $style', (t) async {
      const h = 640.0;
      await start(t, layout: 'touch', size: const Size(390, h), style: style);
      app.settings.nav = ['home', 'library', 'downloads', 'history', 'blacklist', 'settings'];
      await t.runAsync(() async {
        for (var i = 0; i < 12; i++) {
          final d = await Directory(p.join(app.library.root(), 'Saved $i')).create(recursive: true);
          await File(p.join(d.path, '1.png')).writeAsBytes([0x89, 0x50, 0x4E, 0x47]);
        }
        await app.library.scan();
      });
      for (var i = 0; i < 20; i++) {
        final g = Gallery(source: 'none', id: '$i', title: 'Item $i', pages: 3);
        app.downloads.tasks.add(DlTask(g, DlStatus.paused));
        app.history.record(g, 1);
      }
      app.settings.rules = [for (var i = 0; i < 20; i++) BlRule(pattern: 'tag $i')];
      t.view.padding = const FakeViewPadding(top: 40, bottom: 48);
      t.view.viewPadding = const FakeViewPadding(top: 40, bottom: 48);
      await t.pumpWidget(const ReaderApp());
      await t.pumpAndSettle();
      final wrong = <String>[];
      for (final page in pages) {
        await open(page);
        await t.pumpAndSettle();
        final pos = mainList(t);
        if (pos == null || pos.maxScrollExtent < 200) continue;
        await toEnd(t, h);
        final top = t.getRect(shellBar).top, text = lowestText(t, h);
        if (nav.bars.hidden != 0) wrong.add('$page: bar ${nav.bars.hidden} folded at the end');
        if (text > top + .5) wrong.add('$page: text down to $text under the bar at $top');
        await t.dragFrom(const Offset(195, 300), const Offset(0, 3000));
        await t.pumpAndSettle();
      }
      expect(wrong, isEmpty);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('Browse\'s search bar stays put while scrolling', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 600), style: 'material');
    for (final n in ['A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'I', 'J', 'K', 'L', 'M', 'N', 'O', 'P']) {
      app.sources[n] = FeedSource(n, n);
    }
    app.settings
      ..set('nav.search', true)
      ..set('grid.width', 170.0) // large enough that the page scrolls
      ..set('browse.feeds', 'tabs')
      ..tabs = [FeedTab('Latest', 'A', SearchQuery())];
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    nav.go('home');
    await t.pumpAndSettle();
    final search = find.byType(SearchLauncher).hitTestable();
    final before = t.getRect(search);
    await t.dragFrom(const Offset(195, 450), const Offset(0, -200));
    await t.pumpAndSettle();
    expect(nav.bars.hidden, 1);
    expect(t.getRect(search), before);
    await t.pumpWidget(const SizedBox());
  });

  for (final (labels, dense, inset) in const [(true, false, 48.0), (false, false, 48.0), (true, true, 0.0), (false, true, 24.0)]) {
    testWidgets('the room lists leave is the bar\'s height (labels $labels, compact $dense, inset $inset)', (t) async {
      await openFavorites(t, size: const Size(390, 844), style: 'material');
      app.settings
        ..set('nav.labels', labels)
        ..set('theme.density', dense);
      t.view.padding = FakeViewPadding(top: 40, bottom: inset);
      t.view.viewPadding = FakeViewPadding(top: 40, bottom: inset);
      await t.pumpAndSettle();
      expect(BarRoom.of(t.element(find.byType(Scrollable).first)), t.getSize(shellBar).height);
      await t.pumpWidget(const SizedBox());
    });
  }
}
