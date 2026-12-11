import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/gallery_card.dart';
import 'package:hon/ui/library_screen.dart';
import 'package:material_ui/material_ui.dart';

import 'library_screen_test.dart' as l;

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
  // Measured on the owner's phone: a swipe's frames took 7–13 ms (budget 8.3 at 120 Hz) while the
  // tabs following the finger relaid the whole page, and the settle after it rebuilt every widget
  // for 200 ms as the theme animated (saving the category changed a setting).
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

  // 300 series of 150 chapters: each swipe sorted and counted the unread chapters of the
  // category coming in twice and of the one going out once, in the frames the swipe began and
  // ended, and saving the category rebuilt the app.
  testWidgets('a swipe finds both categories ready, and reading counts only its own series again', (t) async {
    await l.start(t);
    app.settings.set('theme.animations', true);
    final fmc = app.shelf.addCategory('FMC'), manhwa = app.shelf.addCategory('Manhwa');
    for (var i = 0; i < 60; i++) {
      app.shelf.add(l.series('s$i', 'Title $i', chapters: 150), categories: [i.isEven ? fmc.id : manhwa.id]);
    }
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 1)); // the neighbours, once the list is still

    final rows = rowsWorkedOut, unread = unreadCounted, settings = app.settings.generation;
    final g = await t.startGesture(t.getCenter(find.byType(GalleryGrid)));
    for (var i = 0; i < 6; i++) {
      await g.moveBy(const Offset(-40, 0));
      await t.pump(const Duration(milliseconds: 8));
    }
    await g.up();
    await t.pumpAndSettle();
    expect(app.settings.libraryTab, fmc.id);
    expect(rowsWorkedOut, rows, reason: 'a category was worked out during the swipe');
    expect(unreadCounted, unread);
    expect(app.settings.generation, settings, reason: 'saving the category told every settings listener');

    final s = app.shelf.entries.values.first.gallery;
    app.history.record(s.chapterOf(s.chapters.first.withPages(4)), 3);
    await t.pump();
    expect(unreadCounted, unread + 1, reason: 'reading one chapter counted other series again');
    await t.pumpAndSettle();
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
