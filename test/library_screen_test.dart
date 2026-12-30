import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/downloads.dart';
import 'package:hon/core/library.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/query.dart' show titlesFolded;
import 'package:hon/core/secrets.dart';
import 'package:hon/core/shelf.dart';
import 'package:hon/sources/source.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:hon/ui/gallery_card.dart';
import 'package:hon/ui/library_screen.dart';
import 'package:hon/ui/downloads_screen.dart';
import 'package:hon/ui/settings_screen.dart';
import 'package:hon/ui/shell.dart';
import 'package:material_ui/material_ui.dart';
import 'package:hon/core/work.dart';
import 'package:hon/ui/navigation.dart';
import 'package:hon/ui/library_top.dart';

late Directory dir;

Future<void> start(WidgetTester t, {String layout = 'touch', Size size = const Size(390, 844), String style = 'material'}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.runAsync(() async {
    dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.existsSync() ? dir.deleteSync(recursive: true) : null);
    app = await App.create(dataDir: dir.path, libraryDir: '${dir.path}/lib', secrets: Secrets(null), persist: false);
  });
  app.settings
    ..set('ui.layout', layout)
    ..set('ui.style', style)
    ..set('theme.motion', 'off');
}

Gallery series(String id, String title, {int chapters = 3}) => Gallery(
    source: 'plain',
    id: id,
    title: title,
    kind: 'series',
    chapters: [for (var i = 1; i <= chapters; i++) Chapter(id: '$i', title: '', number: i.toDouble(), pages: 4)]);

Gallery single(String id, String title) => Gallery(source: 'plain', id: id, title: title, pages: 4);

/// Reading: Alpha (series, 1 of 3 read). Done: Beta. Not in any category: Gamma, also saved.
/// Saved but not in the library: Delta.
late ShelfCategory reading, done;

void fill() {
  reading = app.shelf.addCategory('Reading');
  done = app.shelf.addCategory('Done');
  final alpha = series('1', 'Alpha');
  app.shelf.add(alpha, categories: [reading.id]);
  app.shelf.add(single('2', 'Beta'), categories: [done.id]);
  app.shelf.add(single('3', 'Gamma'));
  app.history.markRead([alpha.chapterOf(alpha.chapters.first), single('2', 'Beta')]);
  final delta = single('4', 'Delta'), gamma = single('3', 'Gamma');
  final d = LibraryItem(delta, '${dir.path}/lib/delta', DateTime(2020)), g = LibraryItem(gamma, '${dir.path}/lib/gamma', DateTime(2021));
  app.library
    ..items = [d, g]
    ..byKey = {delta.key: d, gamma.key: g};
}

/// Goes to a category by its name in the title line, which may have to be scrolled to first.
Future<void> category(WidgetTester t, String name) async {
  final f = find.text(name).first;
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
}

Iterable<String> shown() => find.byType(GalleryCard).evaluate().map((e) => (e.widget as GalleryCard).gallery.title);

/// The site of [series]: one chapter more than the library knows.
class Grown extends Source {
  @override
  String get id => 'plain';
  @override
  String get name => 'Plain';
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async => series(g.id, g.title, chapters: 4);
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  for (final clicked in [true, false]) {
    testWidgets('Ctrl+click on a cover adds to the one ${clicked ? 'clicked before' : 'the Library opened on'}', (t) async {
      await start(t, layout: 'desktop', size: const Size(1400, 860));
      fill();
      await t.pumpWidget(const MaterialApp(home: LibraryScreen()));
      await t.pumpAndSettle();
      Finder card(String s) => find.ancestor(of: find.descendant(of: find.byType(GalleryCard), matching: find.text(s)), matching: find.byType(GalleryCard));
      Set<String> checked() => {
            for (final s in ['Alpha', 'Beta', 'Gamma'])
              if (find.descendant(of: card(s), matching: find.byIcon(Icons.check)).evaluate().isNotEmpty) s,
          };
      Future<void> ctrl(String s) async {
        await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await t.tap(card(s));
        await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await t.pumpAndSettle();
      }

      if (clicked) {
        await t.tap(card('Alpha'));
        await t.pumpAndSettle();
      }
      await ctrl('Beta');
      expect(find.text('2 selected'), findsOneWidget);
      final first = clicked ? 'Alpha' : 'Gamma';
      expect(checked(), {first, 'Beta'});
      await ctrl(first);
      expect(checked(), {'Beta'});
      final outline = (t.widgetList<Material>(find.descendant(of: card(first), matching: find.byType(Material))).first.shape! as RoundedRectangleBorder).side;
      expect(outline.color, isNot(Theme.of(t.element(card(first))).colorScheme.primary), reason: 'taken out, it still looked selected');
    });
  }

  testWidgets('a category\'s new sort works out only its own rows again, shows at once and keeps the cards', (t) async {
    await start(t);
    fill();
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    List<GalleryCard> cards() => t.widgetList<GalleryCard>(find.byType(GalleryCard)).toList();
    final before = {for (final c in cards()) c.gallery.title: c};
    expect(before.keys, ['Gamma', 'Beta', 'Alpha']);
    final others = [app.libraryRows.keyOf(reading), app.libraryRows.keyOf(done)];

    final all = app.shelf.all..sort = 'title';
    app.shelf.categoryChanged(all);
    await t.pump();
    expect([for (final c in cards()) c.gallery.title], ['Alpha', 'Beta', 'Gamma']);
    expect([app.libraryRows.keyOf(reading), app.libraryRows.keyOf(done)], others, reason: 'other categories\' rows would be worked out again');
    for (final c in cards()) {
      expect(c, same(before[c.gallery.title]), reason: '${c.gallery.title}\'s card was made again');
    }
  });

  testWidgets('Most unread picked from the options sheet counts nothing in the frame that sorts', (t) async {
    await start(t);
    for (var i = 0; i < 60; i++) {
      app.shelf.add(series('s$i', 'Title $i', chapters: 30));
    }
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Filter, sort and display'));
    await t.pumpAndSettle();
    await t.tap(find.text('Sort'));
    await t.pumpAndSettle();
    final counted = app.libraryRows.unreadCounted, lowered = titlesFolded, languages = app.libraryRows.languagesWorkedOut;
    await t.tap(find.text('Most unread'));
    await t.pump();
    expect(app.libraryRows.unreadCounted, counted, reason: 'every title counted when the sort changed');
    expect(app.shelf.all.sort, 'unread');
    await t.tap(find.text('Title'));
    await t.pump();
    expect(titlesFolded, lowered, reason: 'every title folded when sorting by title');
    expect(app.shelf.all.sort, 'title');
    expect(app.libraryRows.languagesWorkedOut, languages, reason: 'the sheet went through every chapter\'s language again');
  });

  testWidgets('the Language filter lists a language as soon as a title\'s chapters bring it', (t) async {
    await start(t);
    Gallery inLanguage(String id, String lang) => Gallery(source: 'plain', id: id, title: id, kind: 'series',
        chapters: [Chapter(id: '1', title: '', number: 1, pages: 4, language: lang)]);
    final a = inLanguage('a', 'en');
    app.shelf.add(a);
    app.shelf.add(inLanguage('b', 'en'));
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Filter, sort and display'));
    await t.pumpAndSettle();
    expect(find.text('es'), findsNothing);
    app.shelf[a.seriesKey]!.gallery.chapters.add(const Chapter(id: '2', title: '', number: 2, pages: 4, language: 'es'));
    app.shelf.markSeen();
    await t.pumpAndSettle();
    expect(find.text('es'), findsOneWidget);
    expect(find.text('en'), findsOneWidget);
  });

  testWidgets('the "in your library" mark redraws only when the title comes or goes', (t) async {
    await start(t);
    final g = single('9', 'Nine');
    await t.pumpWidget(MaterialApp(home: Scaffold(body: Center(child: SizedBox(width: 160, height: 260, child: GalleryCard(g))))));
    await t.pumpAndSettle();
    expect(find.byIcon(Icons.bookmark), findsNothing);
    var built = 0;
    debugOnRebuildDirtyWidget = (_, _) => built++;
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    app.shelf.markSeen();
    app.shelf.categoryChanged(app.shelf.all);
    await t.pump();
    expect(built, 0, reason: 'shelf changes that aren\'t this title redrew the card');
    app.shelf.add(g);
    await t.pump();
    expect(find.byIcon(Icons.bookmark), findsOneWidget);
    app.shelf.remove(g.seriesKey);
    await t.pump();
    expect(find.byIcon(Icons.bookmark), findsNothing);
  });

  for (final style in ['ios', 'material']) {
    testWidgets('scrolled down, the library shows its search and filter once ($style)', (t) async {
      await start(t, style: style);
      for (var i = 0; i < 30; i++) {
        app.shelf.add(single('x$i', 'Title $i'));
      }
      await t.pumpWidget(const ReaderApp());
      await t.pumpAndSettle();
      await t.drag(find.byType(GalleryGrid), const Offset(0, -600));
      await t.pumpAndSettle();
      for (final tip in ['Search the library', 'Filter, sort and display']) {
        expect(find.byTooltip(tip).hitTestable(), findsOneWidget, reason: tip);
      }
    });
  }

  // The list draws past its top so the category tabs can stay put during a swipe.
  for (final style in ['ios', 'material']) {
    testWidgets('scrolled while selecting, the selection bar stays on top of the cards ($style)', (t) async {
      await start(t, style: style);
      app.shelf.addCategory('Reading');
      for (var i = 0; i < 30; i++) {
        app.shelf.add(single('x$i', 'Title $i'));
      }
      final shot = GlobalKey();
      await t.pumpWidget(RepaintBoundary(key: shot, child: const ReaderApp()));
      await t.pumpAndSettle();
      await t.longPress(find.text('Title 29'));
      await t.pumpAndSettle();
      await t.tap(find.text('Select').last);
      await t.pumpAndSettle();
      // An empty spot on the bar, between "1 selected" and its buttons.
      final text = t.getRect(find.text('1 selected')), icons = t.getRect(find.byTooltip('Select all'));
      final spot = Offset(text.right + 8, text.center.dy);
      expect(spot.dx, lessThan(icons.left - 100));
      Future<int> pixel() async => (await t.runAsync(() async {
            final img = await (shot.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
            final b = (await img.toByteData())!;
            return b.getUint32((spot.dy.round() * img.width + spot.dx.round()) * 4);
          }))!;
      final bar = await pixel();
      for (var i = 0; i < 6; i++) {
        await t.drag(find.byType(GalleryGrid), const Offset(0, -120));
        await t.pump(const Duration(milliseconds: 50));
      }
      await t.pumpAndSettle();
      expect(t.getRect(find.text('1 selected')).center, text.center, reason: 'the bar moved');
      expect((await pixel()).toRadixString(16), bar.toRadixString(16), reason: 'a card is drawn over the bar');
      await t.tap(find.byTooltip('Select all'));
      await t.pumpAndSettle();
      expect(find.text('30 selected'), findsOneWidget);
    });
  }

  testWidgets('a cover found once draws in the first frame of a new card (no flash after a category swipe)', (t) async {
    await start(t);
    final g = single('9', 'Folder');
    final it = LibraryItem(g, '${dir.path}/lib/folder', DateTime(2020));
    await t.runAsync(() async {
      await Directory(it.path).create(recursive: true);
      await File('${it.path}/001.png').writeAsBytes([0]);
      expect(await app.library.cover(it), isNotNull);
    });
    await t.pumpWidget(MaterialApp(home: GalleryCover(g, item: it, width: 100)));
    expect(find.byType(Image), findsOneWidget);
  });

  for (final (layout, size, style) in const [
    ('desktop', Size(1400, 860), 'auto'),
    ('desktop', Size(940, 800), 'auto'),
    ('desktop', Size(640, 700), 'auto'),
    ('touch', Size(390, 844), 'material'),
    ('touch', Size(390, 844), 'ios'),
    ('touch', Size(1024, 1366), 'ios'),
  ]) {
    testWidgets('categories switch what the library lists ($layout ${size.width.toInt()}px $style)', (t) async {
      await start(t, layout: layout, size: size, style: style);
      // From 900 px the sidebar lists them; this screen is shown without one.
      app.settings.set('side.categories', false);
      fill();
      await t.pumpWidget(const MaterialApp(home: LibraryScreen()));
      await t.pumpAndSettle();
      expect(shown().toSet(), {'Alpha', 'Beta', 'Gamma'}, reason: 'Delta is only downloaded');

      await category(t, 'Reading');
      expect(shown(), ['Alpha']);
      await category(t, 'Done');
      expect(shown(), ['Beta']);
      await category(t, 'All');
      expect(shown(), hasLength(3));
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  // Swiping sideways moves between categories.
  for (final style in ['material', 'ios']) {
    testWidgets('swiping sideways moves through the categories ($style)', (t) async {
      await start(t, style: style);
      fill();
      await t.pumpWidget(const MaterialApp(home: LibraryScreen()));
      await t.pumpAndSettle();
      final grid = find.byType(GalleryGrid);
      expect(shown(), hasLength(3));

      await t.fling(grid, const Offset(-300, 0), 1000);
      await t.pumpAndSettle();
      expect(shown(), ['Alpha'], reason: 'All → Reading');
      expect(nav.libraryTab.value, reading.id);
      await t.fling(grid, const Offset(-300, 0), 1000);
      await t.pumpAndSettle();
      expect(shown(), ['Beta'], reason: 'Reading → Done');
      await t.fling(grid, const Offset(-300, 0), 1000);
      await t.pumpAndSettle();
      expect(shown(), ['Beta'], reason: 'nothing after the last');
      await t.fling(grid, const Offset(300, 0), 1000);
      await t.pumpAndSettle();
      expect(shown(), ['Alpha'], reason: 'back to Reading');

      // A short, slow drag springs back; the tabs stay put while the list moves.
      final tabAt = t.getTopLeft(find.text('Reading')), listAt = t.getTopLeft(find.text('Alpha')).dx;
      final g = await t.startGesture(t.getCenter(grid));
      for (var i = 0; i < 6; i++) {
        await g.moveBy(const Offset(-10, 0));
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(t.getTopLeft(find.text('Reading')), tabAt);
      expect(t.getTopLeft(find.text('Alpha')).dx, lessThan(listAt), reason: 'the list follows the finger');
      // Neighbours must show during the swipe, not only after it ends.
      expect(find.text('Beta'), findsOneWidget, reason: "Done's titles show beside Reading's while swiping");
      expect(t.getTopLeft(find.text('Beta')).dx, lessThan(390));
      await g.up();
      await t.pumpAndSettle();
      expect(nav.libraryTab.value, reading.id);
      expect(t.takeException(), isNull);

      // Not while picking titles, nor when turned off.
      await t.longPress(find.text('Alpha'));
      await t.pumpAndSettle();
      await t.tap(find.text('Select').last);
      await t.pumpAndSettle();
      expect(find.text('1 selected'), findsOneWidget);
      await t.fling(grid, const Offset(-300, 0), 1000);
      await t.pumpAndSettle();
      expect(nav.libraryTab.value, reading.id);
      await t.tap(find.byTooltip('Clear'));
      await t.pumpAndSettle();
      app.settings.set('lib.swipe', false);
      await t.pumpAndSettle();
      await t.fling(grid, const Offset(-300, 0), 1000);
      await t.pumpAndSettle();
      expect(nav.libraryTab.value, reading.id);
      await t.pumpWidget(const SizedBox());
    });
  }

  // Reopens where it was left, not on All every time.
  testWidgets('the library opens on the category it was left on, unless the user wants All', (t) async {
    await start(t);
    fill();
    Future<void> launch() async {
      await t.pumpWidget(const SizedBox());
      // As a new start of the app has it, with what was saved.
      final saved = app.settings.libraryTab;
      nav.libraryTab.value = Shelf.allId;
      app.settings.libraryTab = saved;
      await t.pumpWidget(const ReaderApp());
      await t.pump();
      nav.go('library');
      await t.pumpAndSettle();
    }

    await launch();
    expect(shown().toSet(), {'Alpha', 'Beta', 'Gamma'});
    await category(t, 'Reading');
    expect(shown(), ['Alpha']);
    expect(app.settings.libraryTab, reading.id);

    await launch();
    expect(shown(), ['Alpha'], reason: 'back on Reading');

    app.settings.set('lib.openOn', 'all');
    await launch();
    expect(shown(), hasLength(3));

    app.settings.set('lib.openOn', 'last');
    await category(t, 'Done');
    app.shelf.deleteCategory(done.id);
    await launch();
    expect(shown(), hasLength(3), reason: 'a deleted category leaves All');
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('All is always a tab, and + makes a category; counts on tabs and the total when wanted', (t) async {
    await start(t);
    app.shelf.add(single('3', 'Gamma'));
    await t.pumpWidget(const MaterialApp(home: LibraryScreen()));
    await t.pumpAndSettle();
    expect(find.byType(CategoryLine), findsOneWidget);
    expect(find.text('All'), findsOneWidget);
    expect(shown(), ['Gamma']);

    await t.tap(find.byTooltip('New category'));
    await t.pumpAndSettle();
    await t.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), 'Later');
    await t.tap(find.widgetWithText(FilledButton, 'Create'));
    await t.pumpAndSettle();
    expect(app.shelf.categories.single.name, 'Later');
    await t.tap(find.text('Later'));
    await t.pumpAndSettle();
    expect(find.text('Nothing in Later yet'), findsOneWidget);

    app.settings.set('lib.tabCounts', true);
    await t.pumpAndSettle();
    expect(find.text('All  1'), findsOneWidget);
    expect(find.text('Later  0'), findsOneWidget);

    await t.tap(find.text('All  1'));
    await t.pumpAndSettle();
    expect(find.text('1 title'), findsNothing); // the total only when wanted
    app.settings.set('lib.count', true);
    await t.pumpAndSettle();
    expect(find.text('1 title'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  for (final (layout, size, style) in const [
    ('desktop', Size(900, 700), 'auto'),
    ('desktop', Size(640, 700), 'auto'),
    ('touch', Size(390, 844), 'material'),
    ('touch', Size(390, 844), 'ios'),
    ('touch', Size(1024, 1366), 'ios'),
  ]) {
    testWidgets('search is an icon that opens a field, and closing it shows everything again ($layout $style)', (t) async {
      await start(t, layout: layout, size: size, style: style);
      app.settings.set('side.categories', false);
      fill();
      await t.pumpWidget(const MaterialApp(home: LibraryScreen()));
      await t.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      await t.tap(find.byTooltip('Search the library').first);
      await t.pumpAndSettle();
      // It covers the bar it grew over: the title is under it.
      final bar = t.getRect(find.byType(BarSearch));
      expect(t.getRect(find.byType(TextField)).width, greaterThan(bar.width * .8));
      await t.enterText(find.byType(TextField), 'bet');
      await t.pumpAndSettle();
      expect(shown(), ['Beta']);
      await t.tapAt(t.getCenter(find.byType(GalleryCard).first) + const Offset(0, 300));
      await t.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget, reason: 'with text, a tap elsewhere only hides the keyboard');
      expect(shown(), ['Beta']);
      await t.tap(find.byTooltip('Close search').first);
      await t.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      expect(shown(), hasLength(3));

      // Empty, a tap anywhere else puts it away.
      await t.tap(find.byTooltip('Search the library').first);
      await t.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
      await t.tapAt(t.getBottomLeft(find.byType(GalleryCard).first) + const Offset(4, 30));
      await t.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  // Pull to check for new chapters, like Mihon.
  testWidgets('pulling a category down checks its series for new chapters; ⋯ edits categories', (t) async {
    await start(t);
    fill();
    app.sources['plain'] = Grown();
    await t.pumpWidget(const MaterialApp(home: LibraryScreen()));
    await t.pumpAndSettle();
    Future<void> pull() async {
      await t.fling(find.byType(GalleryCard).first, const Offset(0, 400), 1200);
      await t.pumpAndSettle();
    }

    await category(t, 'Done');
    await pull();
    expect(find.text('No series in Done to check'), findsOneWidget);

    await category(t, 'Reading');
    await pull();
    expect(find.text('1 new chapter'), findsOneWidget);
    expect(app.shelf.updates, hasLength(1));

    await t.tap(find.byTooltip('More'));
    await t.pumpAndSettle();
    await t.tap(find.text('Edit categories'));
    await t.pumpAndSettle();
    expect(find.byType(CategoriesScreen), findsOneWidget);
    expect(find.text('Reading'), findsOneWidget);
    expect(find.text('Done'), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('while library.json comes in, the library says it\'s updating, then shows its titles', (t) async {
    await start(t);
    app.bringingIn.value = true;
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    expect(find.text('Updating your library…'), findsOneWidget);
    app.shelf.add(series('s1', 'Alpha'));
    app.bringingIn.value = false;
    await t.pumpAndSettle();
    expect(find.text('Updating your library…'), findsNothing);
    expect(find.text('Alpha'), findsOneWidget);
  });

  testWidgets('filters, sort and unread counts are per category', (t) async {
    await start(t, layout: 'desktop', size: const Size(1400, 860));
    app.settings.set('side.categories', false);
    fill();
    await t.pumpWidget(const MaterialApp(home: LibraryScreen()));
    await t.pumpAndSettle();

    // Alpha has 2 of 3 chapters unread, Gamma (not a series) counts as one.
    final unread = {for (final e in find.byType(GalleryCard).evaluate()) (e.widget as GalleryCard).gallery.title: (e.widget as GalleryCard).summary?.unread};
    expect(unread, {'Alpha': 2, 'Beta': 0, 'Gamma': 1});
    expect(find.text('2 left'), findsOneWidget);
    expect(find.text('Finished'), findsOneWidget);

    Future<void> sheet([String tab = '']) async {
      await t.tap(find.byIcon(Icons.filter_list).first);
      await t.pumpAndSettle();
      if (tab.isNotEmpty) {
        await t.tap(find.text(tab));
        await t.pumpAndSettle();
      }
    }

    Future<void> close() async {
      await t.tap(find.byTooltip('Close'));
      await t.pumpAndSettle();
    }

    await sheet();
    await t.tap(find.text('Unread'));
    await t.pumpAndSettle();
    await t.tap(find.text('Downloaded'));
    await t.pumpAndSettle();
    await close();
    expect(shown(), ['Gamma']);
    expect(find.text('Filters: 2'), findsOneWidget);

    await sheet();
    await t.tap(find.text('Clear filters'));
    await t.pumpAndSettle();
    await close();
    expect(shown(), hasLength(3));

    await sheet('Sort');
    await t.tap(find.text('Title'));
    await t.pumpAndSettle();
    await close();
    expect(shown(), ['Alpha', 'Beta', 'Gamma']);
    expect(app.shelf.all.sort, 'title');
    expect(reading.sort, 'added');

    await category(t, 'Reading');
    await sheet('Display');
    await t.ensureVisible(find.text('Detailed list'));
    await t.pumpAndSettle();
    await t.tap(find.text('Detailed list'));
    await t.pumpAndSettle();
    await close();
    expect(reading.display, 'list');
    expect(app.shelf.all.display, '');
    expect(app.settings.s('grid.layout'), 'overlay');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a category is renamed and deleted from its tab; its titles stay', (t) async {
    await start(t);
    fill();
    await t.pumpWidget(const MaterialApp(home: LibraryScreen()));
    await t.pumpAndSettle();
    await t.longPress(find.text('Reading'));
    await t.pumpAndSettle();
    await t.tap(find.text('Rename…'));
    await t.pumpAndSettle();
    await t.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), 'Now');
    await t.tap(find.widgetWithText(FilledButton, 'Rename'));
    await t.pumpAndSettle();
    expect(find.text('Now'), findsOneWidget);

    await t.longPress(find.text('Now'));
    await t.pumpAndSettle();
    await t.tap(find.text('Delete…'));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(FilledButton, 'Delete'));
    await t.pumpAndSettle();
    expect(find.text('Now'), findsNothing);
    expect(app.shelf.contains(series('1', 'Alpha')), isTrue);
    expect(shown(), hasLength(3));
    await t.pumpWidget(const SizedBox());
  });

  for (final (layout, size, style) in const [
    ('desktop', Size(1400, 860), 'auto'),
    ('desktop', Size(640, 700), 'auto'),
    ('touch', Size(390, 844), 'material'),
    ('touch', Size(390, 844), 'ios'),
    ('touch', Size(1024, 1366), 'ios'),
  ]) {
    testWidgets('Downloads › Saved lists what is on disk; a saved title joins the library from there ($layout ${size.width.toInt()}px $style)',
        (t) async {
      await start(t, layout: layout, size: size, style: style);
      fill();
      app.settings.set('lib.askCategory', false); // the category picker has tests of its own
      nav.downloadsView.value = null;
      await t.pumpWidget(const MaterialApp(home: DownloadsScreen()));
      await t.pumpAndSettle();
      expect(shown().toSet(), {'Gamma', 'Delta'}, reason: 'nothing downloading, so Saved first');
      expect(find.text('Saved  2'), findsOneWidget);

      await t.tap(find.byIcon(Icons.filter_list).first);
      await t.pumpAndSettle();
      await t.tap(find.text('Not in the library'));
      await t.pumpAndSettle();
      layout == 'desktop' ? await t.tap(find.byTooltip('Close')) : await t.tapAt(const Offset(5, 5));
      await t.pumpAndSettle();
      expect(shown(), ['Delta']);

      if (layout == 'desktop') {
        await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await t.tap(find.descendant(of: find.byType(GalleryCard), matching: find.text('Delta')));
        await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      } else {
        await t.longPress(find.text('Delta'));
        await t.pumpAndSettle();
        await t.tap(find.text('Select').last);
      }
      await t.pumpAndSettle();
      expect(find.text('1 selected'), findsOneWidget);
      final add = find.byTooltip('Add to library');
      await t.tap(add.evaluate().isEmpty ? find.text('Add to library').last : add.last);
      await t.pumpAndSettle();
      expect(app.shelf.contains(single('4', 'Delta')), isTrue);
      expect(shown(), isEmpty, reason: 'it is in the library now');

      await t.tap(find.text('Queue'));
      await t.pumpAndSettle();
      expect(find.text('No downloads here'), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets("a download's row in the queue follows its pages as they are done", (t) async {
    await start(t);
    final a = DlTask(Gallery(source: 'x', id: 'a', title: 'Alpha', pages: 10), DlStatus.running)..done = 1;
    final b = DlTask(Gallery(source: 'x', id: 'b', title: 'Beta', pages: 10), DlStatus.running)..done = 2;
    app.downloads.tasks.addAll([a, b]);
    nav.downloadsView.value = 'queue';
    await t.pumpWidget(const MaterialApp(home: DownloadsScreen()));
    await t.pump();
    expect(find.textContaining('1 of 10 pages'), findsOneWidget);
    a.done = 5;
    app.downloads.progressed(a);
    await t.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('5 of 10 pages'), findsOneWidget);
    expect(find.textContaining('2 of 10 pages'), findsOneWidget);
    app.downloads.tasks.clear();
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the library says once where the downloads went, and can take them back', (t) async {
    await start(t);
    fill();
    app.shelf.movedDownloads = 1;
    await t.pumpWidget(const MaterialApp(home: LibraryScreen()));
    await t.pumpAndSettle();
    expect(find.textContaining('now in Downloads › Saved'), findsOneWidget);
    await t.tap(find.text('Add it to the library'));
    await t.pumpAndSettle();
    expect(app.shelf.contains(single('4', 'Delta')), isTrue);
    expect(find.textContaining('now in Downloads › Saved'), findsNothing);
    expect(shown(), contains('Delta'));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('downloading adds to the library only as the user chose: never, offered, always', (t) async {
    await start(t);
    app.downloads.setPaused(true);
    late BuildContext ctx;
    await t.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (c) {
      ctx = c;
      return const SizedBox();
    }))));
    expect(app.settings.s('dl.addToLibrary'), 'never');
    queueDownloads(ctx, [single('1', 'One')]);
    await t.pump();
    expect(app.shelf.contains(single('1', 'One')), isFalse);
    expect(find.text('Add to library'), findsNothing);

    app.settings.set('dl.addToLibrary', 'ask');
    queueDownloads(ctx, [single('2', 'Two')]);
    await t.pumpAndSettle();
    expect(app.shelf.contains(single('2', 'Two')), isFalse);
    await t.tap(find.text('Add to library'));
    await t.pumpAndSettle();
    expect(app.shelf.contains(single('2', 'Two')), isTrue);

    app.settings.set('dl.addToLibrary', 'always');
    final s = series('3', 'Three');
    queueDownloads(ctx, [s.chapterOf(s.chapters.first)]);
    await t.pump();
    expect(app.shelf.contains(s), isTrue, reason: 'a chapter brings its series');
    expect(app.shelf.entries.containsKey('plain:3'), isTrue);

    app.keepDownload(single('4', 'Synced'));
    expect(app.shelf.contains(single('4', 'Synced')), isTrue);
    app.settings.set('dl.addToLibrary', 'ask');
    app.keepDownload(single('5', 'Synced too'));
    expect(app.shelf.contains(single('5', 'Synced too')), isFalse, reason: 'a sync has nobody to ask');
    expect(app.settings.b('upd.downloaded'), isFalse, reason: 'updates check the library only');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Settings › Library makes categories', (t) async {
    await start(t, layout: 'desktop', size: const Size(1400, 860));
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: SingleChildScrollView(child: LibraryPage()))));
    await t.pumpAndSettle();
    expect(find.text('All'), findsOneWidget);
    await t.tap(find.text('New'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'Doujins');
    await t.tap(find.widgetWithText(FilledButton, 'Create'));
    await t.pumpAndSettle();
    expect(app.shelf.categories.single.name, 'Doujins');
    expect(find.text('0 titles · checked for new chapters'), findsNWidgets(2), reason: 'All and Doujins');
    expect(find.text('Downloading also adds to the library'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the sidebar lists categories under Library', (t) async {
    await start(t, layout: 'desktop', size: const Size(1400, 860));
    fill();
    app.settings.nav = ['library', 'history', 'settings'];
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    nav.go('library');
    await t.pumpAndSettle();
    final side = find.byType(Sidebar);
    expect(find.descendant(of: side, matching: find.text('Reading')), findsOneWidget);
    await t.tap(find.descendant(of: side, matching: find.text('Done')));
    await t.pumpAndSettle();
    expect(shown(), ['Beta']);
    expect(find.byType(ChoiceChip), findsNothing, reason: 'the sidebar has them');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a series shows one chapter count: unread while there are some, else none (or the total, if wanted)', (t) async {
    await start(t);
    final alpha = series('1', 'Alpha');
    app.shelf.add(alpha);
    app.settings.set('grid.layout', 'cover');
    await t.pumpWidget(const MaterialApp(home: LibraryScreen()));
    await t.pumpAndSettle();
    expect(find.text('3'), findsOneWidget);
    expect(find.text('3 ch'), findsNothing);

    app.history.markRead([for (final c in alpha.chapters) alpha.chapterOf(c)]);
    await t.pumpAndSettle();
    expect(find.text('3'), findsNothing);
    expect(find.text('3 ch'), findsNothing);
    app.settings.set('grid.badgeDone', true);
    await t.pumpAndSettle();
    expect(find.text('3 ch'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('an empty Library leads to Browse, before the imports', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    nav.go('library');
    await t.pumpAndSettle();
    final browse = find.widgetWithText(FilledButton, 'Browse');
    expect(t.getRect(browse).top, lessThan(t.getRect(find.text('Import files…')).top));
    await t.tap(browse);
    await t.pumpAndSettle();
    expect(nav.current, 'home');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('on a small phone with large text, everything in an empty Library can be reached', (t) async {
    await start(t, layout: 'touch', size: const Size(360, 560), style: 'material');
    t.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    nav.go('library');
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    final last = find.widgetWithText(FieldRow, 'Import a full backup…');
    await t.drag(find.text('Nothing here yet'), const Offset(0, -900));
    await t.pumpAndSettle();
    expect(t.getRect(last).bottom, lessThanOrEqualTo(t.getRect(find.byType(NavigationBar)).top));
    await t.pumpWidget(const SizedBox());
  });
}
