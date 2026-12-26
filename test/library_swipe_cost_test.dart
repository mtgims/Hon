import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/gallery_card.dart';
import 'package:material_ui/material_ui.dart';

import 'library_screen_test.dart' as l;
import 'package:hon/ui/navigation.dart';

/// What [frames] pumps rebuild and lay out, by type.
Future<({int builds, Map<String, int> layouts})> measure(WidgetTester t, Future<void> Function() frames) async {
  var builds = 0;
  final logged = <String>[];
  final before = debugPrint;
  debugOnRebuildDirtyWidget = (_, _) => builds++;
  debugPrint = (String? m, {int? wrapWidth}) => logged.add(m ?? '');
  debugPrintLayouts = true;
  try {
    await frames();
  } finally {
    debugPrintLayouts = false;
    debugPrint = before;
    debugOnRebuildDirtyWidget = null;
  }
  final layouts = <String, int>{};
  for (final m in logged.where((m) => m.startsWith('Laying out'))) {
    final k = m.split(' ').firstWhere((w) => w.contains('Render'), orElse: () => '?').split('#').first;
    layouts[k] = (layouts[k] ?? 0) + 1;
  }
  return (builds: builds, layouts: layouts);
}

void main() {
  testWidgets('a swipe that starts while the last one is still sliding moves on from the category it slid to', (t) async {
    await l.start(t);
    app.settings.set('theme.animations', true);
    final a = app.shelf.addCategory('A'), b = app.shelf.addCategory('B'), c = app.shelf.addCategory('C');
    for (var i = 0; i < 9; i++) {
      app.shelf.add(l.single('x$i', 'Title $i'), categories: [[a, b, c][i % 3].id]);
    }
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 2));
    Future<void> swipe(double dx) async {
      final g = await t.startGesture(const Offset(250, 500));
      for (var i = 0; i < 5; i++) {
        await g.moveBy(Offset(dx / 5, 0));
        await t.pump(const Duration(milliseconds: 8));
      }
      await g.up();
      for (var i = 0; i < 3; i++) {
        await t.pump(const Duration(milliseconds: 16));
      }
    }

    await swipe(-300);
    expect(nav.libraryTab.value, app.shelf.all.id, reason: 'still sliding');
    await swipe(-300);
    await t.pumpAndSettle();
    expect(nav.libraryTab.value, b.id, reason: 'two quick swipes moved one category');
    expect(find.text('Title 1'), findsOneWidget);

    await swipe(300);
    await swipe(300);
    await t.pumpAndSettle();
    expect(nav.libraryTab.value, app.shelf.all.id);

    // Caught on its way back, a short swipe stays where it was.
    final g = await t.startGesture(const Offset(250, 500));
    await g.moveBy(const Offset(-60, 0));
    await t.pump(const Duration(milliseconds: 8));
    await g.up();
    await t.pump(const Duration(milliseconds: 16));
    await swipe(-300);
    await t.pumpAndSettle();
    expect(nav.libraryTab.value, a.id);
    expect(t.takeException(), isNull);
  });

  testWidgets('a category swipe moves the lists without laying out or rebuilding the page', (t) async {
    await l.start(t);
    app.settings.set('theme.animations', true);
    final fmc = app.shelf.addCategory('FMC');
    for (var i = 0; i < 6; i++) {
      app.shelf.add(l.single('x$i', 'Title $i'), categories: [if (i < 2) fmc.id]);
    }
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    final g = await t.startGesture(t.getCenter(find.byType(GalleryGrid)));
    for (var i = 0; i < 2; i++) {
      await g.moveBy(const Offset(-30, 0));
      await t.pump(const Duration(milliseconds: 8));
    }

    final drag = await measure(t, () async {
      for (var i = 0; i < 5; i++) {
        await g.moveBy(const Offset(-30, 0));
        await t.pump(const Duration(milliseconds: 8));
      }
    });
    for (final whole in ['RenderCustomMultiChildLayoutBox', 'RenderViewport', 'RenderFlex']) {
      expect(drag.layouts[whole], isNull, reason: 'dragging laid out $whole: ${drag.layouts}');
    }
    expect(drag.builds, lessThan(100));

    await g.up();
    await t.pump(const Duration(milliseconds: 8)); // the frame that switches category
    final settle = await measure(t, () async {
      for (var i = 0; i < 5; i++) {
        await t.pump(const Duration(milliseconds: 8));
      }
    });
    expect(settle.builds, lessThan(200), reason: 'the settle rebuilt the page');
    expect(settle.layouts['RenderCustomMultiChildLayoutBox'], isNull, reason: '${settle.layouts}');
    await t.pumpAndSettle();
    expect(app.settings.libraryTab, fmc.id);
  });

  testWidgets('a swipe finds both categories ready, and reading counts only its own series again', (t) async {
    await l.start(t);
    app.settings.set('theme.animations', true);
    final fmc = app.shelf.addCategory('FMC'), manhwa = app.shelf.addCategory('Manhwa');
    final added = [for (var i = 0; i < 60; i++) l.series('s$i', 'Title $i', chapters: 150)];
    for (final (i, g) in added.indexed) {
      app.shelf.add(g, categories: [i.isEven ? fmc.id : manhwa.id]);
    }
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 1)); // the neighbours, once the list is still

    final rows = app.libraryRows.rowsWorkedOut, unread = app.libraryRows.unreadCounted, settings = app.settings.generation;
    final g = await t.startGesture(t.getCenter(find.byType(GalleryGrid)));
    for (var i = 0; i < 6; i++) {
      await g.moveBy(const Offset(-40, 0));
      await t.pump(const Duration(milliseconds: 8));
    }
    await g.up();
    for (var i = 0; i < 40 && app.settings.libraryTab != fmc.id; i++) {
      await t.pump(const Duration(milliseconds: 16));
    }
    await t.pump(const Duration(milliseconds: 16));
    expect(app.settings.libraryTab, fmc.id);
    expect(app.libraryRows.rowsWorkedOut, rows, reason: 'a category was worked out during the swipe');
    expect(app.libraryRows.unreadCounted, unread);
    expect(app.settings.generation, settings, reason: 'saving the category told every settings listener');

    final s = added.first;
    app.history.record(s.chapterOf(s.chapters.first.withPages(4)), 3);
    await t.pump();
    expect(app.libraryRows.unreadCounted, lessThanOrEqualTo(unread + 1), reason: 'reading one chapter counted other series again');
    await t.pumpAndSettle();
  });

  testWidgets('only chapter filter settings count unread chapters again', (t) async {
    await l.start(t);
    for (var i = 0; i < 20; i++) {
      app.shelf.add(l.series('s$i', 'Title $i', chapters: 30));
    }
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    final unread = app.libraryRows.unreadCounted;
    app.settings.set('about.seen', '9.9.9');
    await t.pumpAndSettle();
    expect(app.libraryRows.unreadCounted, unread, reason: 'an unrelated setting counted every title again');
    app.settings.set('chapters.onePerNumber', false);
    await t.pumpAndSettle();
    expect(app.libraryRows.unreadCounted, greaterThan(unread));
  });

  testWidgets('the library counts unread chapters only for the titles it shows, unless it sorts or filters by them', (t) async {
    await l.start(t);
    for (var i = 0; i < 200; i++) {
      app.shelf.add(l.series('s$i', 'Title $i', chapters: 10));
    }
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    expect(app.libraryRows.unreadCounted, lessThan(100), reason: 'every title was counted');
    await t.pumpAndSettle();
    final c = app.shelf.all;
    c.sort = 'unread';
    app.shelf.categoryChanged(c);
    await t.pumpAndSettle();
    expect(app.libraryRows.unreadCounted, greaterThanOrEqualTo(200));
  });

  testWidgets('typing in search builds only the shown category; the others wait until it is still', (t) async {
    await l.start(t);
    final fmc = app.shelf.addCategory('FMC'), manhwa = app.shelf.addCategory('Manhwa');
    for (var i = 0; i < 40; i++) {
      app.shelf.add(l.series('s$i', 'Title $i'), categories: [i.isEven ? fmc.id : manhwa.id]);
    }
    nav.libraryTab.value = fmc.id;
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    Future<void> still() async {
      for (var i = 0; i < 20; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
    }

    await still();
    Finder grids() => find.byType(GalleryGrid, skipOffstage: false);
    final ready = grids().evaluate().length;
    expect(ready, greaterThan(1), reason: 'the neighbours are ready');

    await t.tap(find.byTooltip('Search the library').first);
    await t.pumpAndSettle();
    for (final q in ['t', 'ti', 'tit']) {
      await t.enterText(find.byType(TextField), q);
      await t.pump();
      expect(grids(), findsOneWidget, reason: 'the neighbours were built again with "$q"');
    }
    await still();
    expect(grids(), findsNWidgets(ready));
  });

  testWidgets('typing in search builds no card that stays listed', (t) async {
    await l.start(t);
    for (var i = 0; i < 40; i++) {
      app.shelf.add(l.series('s$i', 'Some title $i'));
    }
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Search the library').first);
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 's');
    await t.pumpAndSettle();
    var cards = 0;
    debugOnRebuildDirtyWidget = (e, _) => e.widget is GalleryCard ? cards++ : null;
    await t.enterText(find.byType(TextField), 'so');
    await t.pump();
    debugOnRebuildDirtyWidget = null;
    expect(cards, 0);
    await t.enterText(find.byType(TextField), 'title 39');
    await t.pumpAndSettle();
    expect(find.byType(GalleryCard), findsOneWidget, reason: 'the kept cards were shown for other results');
  });

  testWidgets('picking a title while selecting rebuilds only its card', (t) async {
    await l.start(t);
    for (var i = 0; i < 30; i++) {
      app.shelf.add(l.single('x$i', 'Title $i'));
    }
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    await t.longPress(find.text('Title 29'));
    await t.pumpAndSettle();
    await t.tap(find.text('Select').last);
    await t.pumpAndSettle();
    final tap = await measure(t, () async {
      await t.tap(find.text('Title 28'));
      await t.pump();
    });
    expect(tap.builds, lessThan(300), reason: 'the grid was built again (440 widgets before)');
    expect(find.text('2 selected'), findsOneWidget);
    await t.pumpAndSettle();
  });

  testWidgets('History knows which series have anything read, through reading, removing and clearing', (t) async {
    await l.start(t);
    final a = l.series('a', 'A', chapters: 3), b = l.series('b', 'B', chapters: 3);
    final h = app.history;
    expect(h.anyIn(a.seriesKey), isFalse);
    h.record(a.chapterOf(a.chapters[0].withPages(4)), 1);
    h.record(a.chapterOf(a.chapters[1].withPages(4)), 1);
    h.record(a.chapterOf(a.chapters[1].withPages(4)), 2); // same chapter again
    expect((h.anyIn(a.seriesKey), h.anyIn(b.seriesKey)), (true, false));
    h.markUnread([a.chapterOf(a.chapters[0])]);
    expect(h.anyIn(a.seriesKey), isTrue);
    h.markUnread([a.chapterOf(a.chapters[1])]);
    expect(h.anyIn(a.seriesKey), isFalse);
    h.record(b.chapterOf(b.chapters[0].withPages(4)), 1);
    expect(h.anyIn(b.seriesKey), isTrue);
    h.clear();
    expect(h.anyIn(b.seriesKey), isFalse);
  });

  testWidgets('the theme is the same object while its settings stay the same', (t) async {
    await l.start(t);
    final a = buildTheme(Brightness.dark, desktop: false);
    app.settings.libraryTab = 'something else';
    expect(identical(buildTheme(Brightness.dark, desktop: false), a), isTrue);
    app.settings.set('theme.seed', 0xFF2196F3);
    expect(identical(buildTheme(Brightness.dark, desktop: false), a), isFalse);
  });
}
