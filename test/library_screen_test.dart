import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/library.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/core/shelf.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/gallery_card.dart';
import 'package:hon/ui/library_screen.dart';
import 'package:hon/ui/settings_screen.dart';
import 'package:hon/ui/shell.dart';
import 'package:material_ui/material_ui.dart';

late Directory dir;

Future<void> start(WidgetTester t, {String layout = 'touch', Size size = const Size(390, 844), String style = 'material'}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.runAsync(() async {
    settingsCategory.value = null;
    dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.existsSync() ? dir.deleteSync(recursive: true) : null);
    app = await App.create(dataDir: dir.path, libraryDir: '${dir.path}/lib', secrets: Secrets(null), persist: false);
  });
  app.settings
    ..set('ui.layout', layout)
    ..set('ui.style', style)
    ..set('theme.animations', false);
  libraryTab.value = Shelf.allId;
}

Gallery series(String id, String title, {int chapters = 3}) => Gallery(
    source: 'plain',
    id: id,
    title: title,
    kind: 'series',
    chapters: [for (var i = 1; i <= chapters; i++) Chapter(id: '$i', title: '', number: i.toDouble(), pages: 4)]);

Gallery single(String id, String title) => Gallery(source: 'plain', id: id, title: title, pages: 4);

/// Reading: Alpha (series, 1 of 3 read). Done: Beta. Not in any category: Gamma. Only on disk: Delta.
late ShelfCategory reading, done;

void fill() {
  reading = app.shelf.addCategory('Reading');
  done = app.shelf.addCategory('Done');
  final alpha = series('1', 'Alpha');
  app.shelf.add(alpha, categories: [reading.id]);
  app.shelf.add(single('2', 'Beta'), categories: [done.id]);
  app.shelf.add(single('3', 'Gamma'));
  app.history.markRead([alpha.chapterOf(alpha.chapters.first), single('2', 'Beta')]);
  final delta = single('4', 'Delta');
  final it = LibraryItem(delta, '${dir.path}/lib/delta', DateTime(2020));
  app.library
    ..items = [it]
    ..byKey = {delta.key: it};
}

Iterable<String> shown() => find.byType(GalleryCard).evaluate().map((e) => (e.widget as GalleryCard).gallery.title);

void main() {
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
      expect(shown().toSet(), {'Alpha', 'Beta', 'Gamma', 'Delta'});

      await t.tap(find.text('Reading').first);
      await t.pumpAndSettle();
      expect(shown(), ['Alpha']);
      await t.tap(find.text('Done').first);
      await t.pumpAndSettle();
      expect(shown(), ['Beta']);
      await t.tap(find.text('All').first);
      await t.pumpAndSettle();
      expect(shown(), hasLength(4));
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('without categories there are no tabs; All can be hidden once there are', (t) async {
    await start(t);
    app.shelf.add(single('3', 'Gamma'));
    await t.pumpWidget(const MaterialApp(home: LibraryScreen()));
    await t.pumpAndSettle();
    expect(find.byType(TabBar), findsNothing);
    expect(shown(), ['Gamma']);

    app.settings.set('lib.showAll', false);
    await t.pumpAndSettle();
    expect(shown(), ['Gamma'], reason: 'All stays while there are no categories');

    final c = app.shelf.addCategory('Later');
    await t.pumpAndSettle();
    expect(find.byType(TabBar), findsNothing, reason: 'one tab only');
    expect(find.text('Nothing in Later yet.'), findsOneWidget);
    app.shelf.setCategories(['plain:3'], [c.id]);
    await t.pumpAndSettle();
    expect(shown(), ['Gamma']);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('filters, sort and unread counts are per category', (t) async {
    await start(t, layout: 'desktop', size: const Size(1400, 860));
    app.settings.set('side.categories', false);
    fill();
    await t.pumpWidget(const MaterialApp(home: LibraryScreen()));
    await t.pumpAndSettle();

    // Alpha has 2 of 3 chapters unread, Gamma and Delta (not series) count as one.
    final unread = {for (final e in find.byType(GalleryCard).evaluate()) (e.widget as GalleryCard).gallery.title: (e.widget as GalleryCard).unread};
    expect(unread, {'Alpha': 2, 'Beta': 0, 'Gamma': 1, 'Delta': 1});
    expect(find.text('2'), findsOneWidget);

    await t.tap(find.byTooltip('Filter'));
    await t.pumpAndSettle();
    await t.tap(find.text('Unread'));
    await t.pumpAndSettle();
    expect(shown().toSet(), {'Alpha', 'Gamma', 'Delta'});

    await t.tap(find.byTooltip('Filter'));
    await t.pumpAndSettle();
    await t.tap(find.text('Downloaded'));
    await t.pumpAndSettle();
    expect(shown(), ['Delta']);

    await t.tap(find.byTooltip('Filter'));
    await t.pumpAndSettle();
    await t.tap(find.text('Clear filters'));
    await t.pumpAndSettle();
    expect(shown(), hasLength(4));

    await t.tap(find.byTooltip('Sort'));
    await t.pumpAndSettle();
    await t.tap(find.text('Title'));
    await t.pumpAndSettle();
    expect(shown(), ['Alpha', 'Beta', 'Delta', 'Gamma']);
    expect(app.shelf.all.sort, 'title');
    expect(reading.sort, 'added');

    await t.tap(find.text('Reading').first);
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Layout'));
    await t.pumpAndSettle();
    await t.tap(find.text('Detailed list'));
    await t.pumpAndSettle();
    expect(reading.display, 'list');
    expect(app.shelf.all.display, '');
    expect(app.settings.s('grid.layout'), 'cover');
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
    await t.tap(find.widgetWithText(FilledButton, 'OK'));
    await t.pumpAndSettle();
    expect(find.text('Now'), findsOneWidget);

    await t.longPress(find.text('Now'));
    await t.pumpAndSettle();
    await t.tap(find.text('Delete'));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(FilledButton, 'Delete'));
    await t.pumpAndSettle();
    expect(find.text('Now'), findsNothing);
    expect(app.shelf.contains(series('1', 'Alpha')), isTrue);
    expect(shown(), hasLength(4));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Settings › Library makes categories', (t) async {
    await start(t, layout: 'desktop', size: const Size(1400, 860));
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: SingleChildScrollView(child: LibraryPage()))));
    await t.pumpAndSettle();
    expect(find.text('No categories yet'), findsOneWidget);
    await t.tap(find.text('New category'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'Doujins');
    await t.tap(find.widgetWithText(FilledButton, 'OK'));
    await t.pumpAndSettle();
    expect(app.shelf.categories.single.name, 'Doujins');
    expect(find.text('0 titles'), findsOneWidget);
    expect(find.text('Show the All tab'), findsOneWidget);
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

  testWidgets('a series shows one chapter count: unread while there are some, else the total', (t) async {
    await start(t);
    final alpha = series('1', 'Alpha');
    app.shelf.add(alpha);
    await t.pumpWidget(const MaterialApp(home: LibraryScreen()));
    await t.pumpAndSettle();
    expect(find.text('3'), findsOneWidget);
    expect(find.text('3 ch'), findsNothing);

    app.history.markRead([for (final c in alpha.chapters) alpha.chapterOf(c)]);
    await t.pumpAndSettle();
    expect(find.text('3'), findsNothing);
    expect(find.text('3 ch'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
}
