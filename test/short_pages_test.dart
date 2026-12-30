import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/blacklist.dart';
import 'package:hon/core/downloads.dart';
import 'package:hon/core/models.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:hon/ui/settings_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'favorites_test.dart' show start;
import 'scroll_header_test.dart' show openFavorites;
import 'package:hon/ui/navigation.dart';

// On touch screens the bar folds while scrolling down; a page only a little taller than the screen
// must still reach its end.

const pages = [
  'library', 'updates', 'downloads', 'history', 'blacklist', 'extensions', 'settings',
  'Appearance', 'Cover grid', 'Title page', 'Reader', 'Navigation', 'Feeds', 'Library', 'Shortcuts', 'Extensions', 'Search',
  'Filter behavior', 'Privacy', 'Downloads', 'Network', 'Backup and reset', 'Hon updates', 'About',
];

Future<void> open(String page) async =>
    page == page.toLowerCase() ? nav.go(page) : openSettings(page);

ScrollPosition? mainList(WidgetTester t) {
  final lists = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).evaluate()
      .map((e) => (e as StatefulElement).state as ScrollableState)
      .where((s) => onScreen(s.context) && (s.context.findRenderObject()?.attached ?? false))
      .toList()
    ..sort((a, b) => b.context.size!.height.compareTo(a.context.size!.height));
  return lists.firstOrNull?.position;
}

void main() {
  for (final style in ['material', 'ios']) {
    testWidgets('a page barely taller than the screen scrolls to its end: $style', (t) async {
      const base = 560.0;
      await start(t, layout: 'touch', size: const Size(390, base), style: style);
      app.settings.nav = ['home', 'library', 'downloads', 'history', 'blacklist', 'settings'];
      await t.runAsync(() async {
        for (var i = 0; i < 5; i++) {
          final d = await Directory(p.join(app.library.root(), 'Saved $i')).create(recursive: true);
          await File(p.join(d.path, '1.png')).writeAsBytes([0x89, 0x50, 0x4E, 0x47]);
        }
        await app.library.scan();
      });
      for (var i = 0; i < 6; i++) {
        final g = Gallery(source: 'none', id: '$i', title: 'Item $i', pages: 3);
        app.downloads.tasks.add(DlTask(g, DlStatus.paused));
        app.history.record(g, 1);
      }
      app.settings.rules = [for (var i = 0; i < 6; i++) BlRule(pattern: 'tag $i')];
      await t.pumpWidget(const ReaderApp());
      await t.pumpAndSettle();
      final stuck = <String>[];
      for (final page in pages) {
        for (final extra in const [30.0, 90.0, 130.0]) {
          t.view.physicalSize = const Size(390, base);
          await open(page);
          await t.pumpAndSettle();
          nav.showBars();
          await t.pumpAndSettle();
          final over = mainList(t)?.maxScrollExtent ?? 0;
          if (over <= extra || over > 2500) continue; // can't be made that short here, or far too long
          // [extra] px too tall: around what the bars and a large title give back when they go.
          var h = base + over - extra;
          t.view.physicalSize = Size(390, h);
          await t.pumpAndSettle();
          // A list that builds its rows as they come only guessed its length on the shorter screen.
          h += mainList(t)!.maxScrollExtent - extra;
          t.view.physicalSize = Size(390, h);
          await t.pumpAndSettle();
          final pos = mainList(t)!;
          expect(pos.maxScrollExtent, closeTo(extra, 1), reason: page);
          for (var i = 0; i < 3; i++) {
            await t.dragFrom(Offset(195, h / 2), const Offset(0, -200));
            await t.pumpAndSettle();
          }
          if (pos.pixels < pos.maxScrollExtent - .5) stuck.add('$page +$extra: ${pos.pixels} of ${pos.maxScrollExtent}');
          expect(t.takeException(), isNull, reason: page);
          await t.dragFrom(Offset(195, h / 2), const Offset(0, 600));
          await t.pumpAndSettle();
        }
      }
      expect(stuck, isEmpty);
      await t.pumpWidget(const SizedBox());
    });
  }

  for (final steps in [
    <(String, Object)>[],
    [('ui.style', 'material'), ('ui.style', 'ios')],
    [('nav.style', 'top'), ('nav.style', 'bottom')],
    [('ui.style', 'material'), ('nav.style', 'rail'), ('nav.style', 'auto')],
  ]) {
    testWidgets('a short page left open in another section doesn\'t keep the bars up: $steps', (t) async {
      await openFavorites(t, size: const Size(390, 844), style: 'ios');
      app.settings.nav = ['favorites', 'downloads', 'settings'];
      openSettings('Navigation');
      await t.pumpAndSettle();
      for (final (k, v) in steps) {
        app.settings.set(k, v);
        await t.pumpAndSettle();
      }
      nav.go('favorites');
      await t.pumpAndSettle();
      await t.dragFrom(const Offset(195, 500), const Offset(0, -300));
      await t.pumpAndSettle();
      expect(nav.bars.value, isFalse);
      expect([for (final e in find.byType(HidingBar).evaluate()) e.size!.height], everyElement(0));
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('the sidebar placement on a phone shows the rail, so pages keep their width', (t) async {
    await openFavorites(t, size: const Size(390, 844), style: 'material');
    app.settings.set('nav.style', 'sidebar');
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(find.byType(NavigationRail), findsOneWidget);
    t.view.physicalSize = const Size(1180, 820);
    await t.pumpAndSettle();
    expect(find.byType(NavigationRail), findsNothing);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });
}
