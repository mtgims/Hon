import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/summaries.dart';
import 'package:hon/core/library.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/reading_mode.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/core/shelf.dart';
import 'package:hon/sources/source.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:hon/ui/detail_screen.dart';
import 'package:hon/ui/gallery_card.dart';
import 'package:hon/ui/settings_screen.dart';
import 'package:hon/ui/shelf_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:hon/core/work.dart';

class PlainSource extends Source {
  @override
  String get id => 'plain';
  @override
  String get name => 'Plain';
  @override
  bool get signedIn => false;
  @override
  bool get hasFavorites => false;
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async => g;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class FavSource extends PlainSource {
  final favorited = <String>[];
  @override
  String get id => 'favs';
  @override
  String get name => 'Favs';
  @override
  bool get signedIn => true;
  @override
  bool get hasFavorites => true;
  @override
  bool get canEditFavorites => true;
  @override
  bool? isFavorite(Gallery g) => favorited.contains(g.id);
  @override
  Future<bool> setFavorite(Gallery g, bool on, {String folder = ''}) async {
    favorited.add(g.id);
    return on;
  }

  @override
  Future<ResultPage> favorites({String? cursor, String query = '', String folder = '', Stop? stop}) async =>
      ResultPage([for (var i = 0; i < 3; i++) Gallery(source: id, id: 'f$i', title: 'Fav $i', pages: 2)]);
}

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
  app.sources['plain'] = PlainSource();
}

Gallery series(String id, String title) =>
    Gallery(source: 'plain', id: id, title: title, kind: 'series', chapters: [for (var i = 1; i <= 3; i++) Chapter(id: '$i', title: '', number: i.toDouble(), pages: 4)]);
final five = Gallery(source: 'plain', id: '5', title: 'Five', pages: 3);

/// A gallery page button: labelled on desktop, an icon with a tooltip on touch.
Finder button(String label) {
  final tip = find.byTooltip(label);
  return tip.evaluate().isNotEmpty ? tip.first : find.text(label).first;
}

void main() {
  for (final (layout, size, style) in const [
    ('desktop', Size(1400, 860), 'auto'),
    ('desktop', Size(940, 800), 'auto'),
    ('desktop', Size(640, 700), 'auto'),
    ('touch', Size(390, 844), 'material'),
    ('touch', Size(390, 844), 'ios'),
    ('touch', Size(1024, 1366), 'ios'),
  ]) {
    testWidgets('the gallery page adds to and removes from the library ($layout ${size.width.toInt()}px $style)', (t) async {
      await start(t, layout: layout, size: size, style: style);
      await t.pumpWidget(MaterialApp(home: DetailScreen(five)));
      await t.pumpAndSettle();
      await t.tap(button('Add to library'));
      await t.pumpAndSettle();
      expect(app.shelf.contains(five), isTrue);
      expect(app.shelf['plain:5']!.categories, isEmpty);
      expect(button('In library'), findsOneWidget);

      await t.tap(button('In library'));
      await t.pumpAndSettle();
      await t.tap(find.text('Remove from library'));
      await t.pumpAndSettle();
      expect(app.shelf.contains(five), isFalse);
      expect(find.text('Also delete the files?'), findsNothing);
      expect(button('Add to library'), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets("a series' library menu says how its chapters are downloaded, and a gallery's has nothing of it", (t) async {
    await start(t);
    app.shelf
      ..add(series('s', 'Series'))
      ..add(five);
    Future<void> menu(Gallery g) async {
      await t.pumpWidget(MaterialApp(key: UniqueKey(), home: DetailScreen(g)));
      await t.pumpAndSettle();
      await t.tap(button('In library'));
      await t.pumpAndSettle();
    }

    await menu(series('s', 'Series'));
    await t.tap(find.text('Never'));
    await t.pumpAndSettle();
    expect(app.settings.downloadsFor('plain:s'), 'never');
    await menu(series('s', 'Series'));
    await t.tap(find.text('As in settings'));
    await t.pumpAndSettle();
    expect(app.settings.raw('seriesDownloads'), isNull);
    await menu(five);
    expect(find.text('Automatic downloads'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  for (final style in ['material', 'ios']) {
  testWidgets('adding asks for categories once there are some, unless turned off ($style)', (t) async {
    await start(t, style: style);
    final reading = app.shelf.addCategory('Reading');
    app.shelf.addCategory('Done');
    await t.pumpWidget(MaterialApp(home: DetailScreen(five)));
    await t.pumpAndSettle();

    await t.tap(button('Add to library'));
    await t.pumpAndSettle();
    expect(find.text('Done'), findsWidgets);
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(app.shelf.contains(five), isFalse);

    await t.tap(button('Add to library'));
    await t.pumpAndSettle();
    await t.tap(find.text('Reading'));
    await t.tap(find.widgetWithText(FilledButton, 'Done'));
    await t.pumpAndSettle();
    expect(app.shelf['plain:5']!.categories, [reading.id]);

    app.shelf.remove('plain:5');
    app.settings.set('lib.askCategory', false);
    await t.pumpAndSettle();
    await t.tap(button('Add to library'));
    await t.pumpAndSettle();
    expect(find.text('Reading'), findsNothing);
    expect(app.shelf['plain:5']!.categories, isEmpty);
    await t.pumpWidget(const SizedBox());
  });
  }

  testWidgets('a new category can be made while adding', (t) async {
    await start(t);
    app.shelf.addCategory('Reading');
    await t.pumpWidget(MaterialApp(home: DetailScreen(five)));
    await t.pumpAndSettle();
    await t.tap(button('Add to library'));
    await t.pumpAndSettle();
    await t.tap(find.text('New category'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'Doujins');
    await t.tap(find.widgetWithText(FilledButton, 'Create'));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(FilledButton, 'Done'));
    await t.pumpAndSettle();
    final doujins = app.shelf.categories.firstWhere((c) => c.name == 'Doujins');
    expect(app.shelf['plain:5']!.categories, [doujins.id]);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('removing a downloaded title asks whether the files go too', (t) async {
    await start(t);
    final folder = Directory('${dir.path}/lib/five')..createSync(recursive: true);
    final it = LibraryItem(five, folder.path, DateTime(2026));
    app.library
      ..items = [it]
      ..byKey = {five.key: it};
    app.shelf.add(five);
    await t.pumpWidget(MaterialApp(home: DetailScreen(five, item: it)));
    await t.pumpAndSettle();
    await t.tap(button('In library'));
    await t.pumpAndSettle();
    await t.tap(find.text('Remove from library'));
    await t.pumpAndSettle();
    expect(find.text('Also delete the files?'), findsOneWidget);
    expect(find.text('Remove and delete the files'), findsOneWidget);
    await t.tap(find.text('Remove, keep the files'));
    await t.pumpAndSettle();
    expect(app.shelf.contains(five), isFalse);
    expect(folder.existsSync(), isTrue);
    expect(app.library.items, [it]);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a cover menu adds to the library, then offers categories and removal', (t) async {
    await start(t);
    app.shelf.addCategory('Reading');
    app.settings.set('lib.askCategory', false);
    await t.pumpWidget(MaterialApp(
        home: Scaffold(body: Builder(builder: (c) => TextButton(onPressed: () => showGalleryMenu(c, five), child: const Text('menu'))))));
    await t.tap(find.text('menu'));
    await t.pumpAndSettle();
    expect(find.text('Remove from library'), findsNothing);
    await t.tap(find.text('Add to library'));
    await t.pumpAndSettle();
    expect(app.shelf.contains(five), isTrue);

    await t.tap(find.text('menu'));
    await t.pumpAndSettle();
    expect(find.text('Add to library'), findsNothing);
    expect(find.text('Change categories…'), findsOneWidget);
    expect(find.text('Remove from library'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('covers of titles in the library are marked, if wanted', (t) async {
    await start(t);
    await t.pumpWidget(MaterialApp(home: Scaffold(body: Center(child: SizedBox(width: 170, height: 300, child: GalleryCard(five))))));
    await t.pumpAndSettle();
    expect(find.byIcon(Icons.bookmark), findsNothing);
    app.shelf.add(five);
    await t.pump();
    expect(find.byIcon(Icons.bookmark), findsOneWidget);
    app.settings.set('grid.badgeLibrary', false);
    await t.pumpWidget(MaterialApp(home: Scaffold(body: Center(child: SizedBox(width: 170, height: 300, child: GalleryCard(five))))));
    expect(find.byIcon(Icons.bookmark), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets("covers name a language only where it isn't the library's usual one, unless wanted", (t) async {
    await start(t);
    Gallery of(String id, String language) => Gallery(source: 'plain', id: id, title: id, pages: 3, tags: [Tag('language', language)]);
    Future<void> card(String language) =>
        t.pumpWidget(MaterialApp(home: Scaffold(body: Center(child: SizedBox(width: 170, height: 300, child: GalleryCard(key: UniqueKey(), of('seen', language)))))));
    await card('english');
    expect(find.text('english'), findsOneWidget, reason: 'an empty library has no usual language');
    app.shelf
      ..add(of('1', 'english'))
      ..add(of('2', 'english'))
      ..add(of('3', 'spanish'));
    await card('english');
    expect(find.text('english'), findsNothing);
    await card('spanish');
    expect(find.text('spanish'), findsOneWidget);
    app.shelf
      ..add(of('4', 'spanish'))
      ..add(of('5', 'spanish'));
    await card('spanish');
    expect(find.text('spanish'), findsNothing);
    app.settings.set('grid.language', 'always');
    await card('spanish');
    expect(find.text('spanish'), findsOneWidget);
    app.settings.set('grid.language', 'never');
    await card('english');
    expect(find.text('english'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('downloaded titles are marked outside the Library, unless wanted there too or nowhere', (t) async {
    await start(t);
    app.library.byKey = {five.key: LibraryItem(five, '${dir.path}/lib/five', DateTime(2026))};
    Future<int> marks(String where) async {
      await t.pumpWidget(MaterialApp(home: Scaffold(body: Center(child: SizedBox(width: 170, height: 300, child: GalleryCard(key: UniqueKey(), five, where: where))))));
      return find.byIcon(Icons.download_done).evaluate().length;
    }

    expect((await marks('browse'), await marks('library')), (1, 0));
    app.settings.set('grid.saved', 'always');
    expect((await marks('browse'), await marks('library')), (1, 1));
    app.settings.set('grid.saved', 'never');
    expect((await marks('browse'), await marks('library')), (0, 0));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a series read to the end shows no chapter count or language, unless wanted', (t) async {
    await start(t);
    final g = Gallery(source: 'none', id: 's', title: 'Series', kind: 'series', tags: [Tag('language', 'english')],
        chapters: [for (var i = 1; i <= 3; i++) Chapter(id: 'c$i', title: '', number: i.toDouble(), pages: 4)]);
    Future<void> card(int unread) => t.pumpWidget(MaterialApp(
        home: Scaffold(body: Center(child: SizedBox(width: 170, height: 300, child: GalleryCard(g, where: 'library', summary: TitleSummary(unread, 3, const {}, done: 3 - unread, total: 3)))))));
    app.settings.set('grid.layout', 'cover');
    await card(2);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('english'), findsOneWidget);
    await card(0);
    expect(find.text('3 ch'), findsNothing);
    expect(find.text('english'), findsNothing);
    app.settings.set('grid.badgeDone', true);
    await card(0);
    expect(find.text('3 ch'), findsOneWidget);
    expect(find.text('english'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  for (final style in ['material', 'ios']) {
    testWidgets('importing favorites into a new category, kept pulling ($style)', (t) async {
      await start(t, style: style);
      app.sources['favs'] = FavSource();
      await t.pumpWidget(MaterialApp(
          home: Scaffold(body: Builder(builder: (c) => TextButton(onPressed: () => importFavoritesDialog(c), child: const Text('go'))))));
      await t.tap(find.text('go'));
      await t.pumpAndSettle();
      expect(find.text('New category: Favs favorites'), findsOneWidget);
      await t.tap(find.text('Keep pulling new favorites'));
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(FilledButton, 'Import'));
      await t.pumpAndSettle();
      final c = app.shelf.categories.single;
      expect(c.name, 'Favs favorites');
      expect(c.imports.single.keep, isTrue);
      expect(app.shelf.entries.values.where((e) => e.categories.contains(c.id)), hasLength(3));
      expect(find.text('Added 3 of 3 favorites to Favs favorites'), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('adding to the library favorites on the site only when chosen', (t) async {
    await start(t);
    final s = app.sources['favs'] = FavSource();
    final g = Gallery(source: 'favs', id: '9', title: 'Nine', pages: 3);
    await t.pumpWidget(MaterialApp(home: DetailScreen(g)));
    await t.pumpAndSettle();
    await t.tap(button('Add to library'));
    await t.pumpAndSettle();
    expect(s.favorited, isEmpty);

    app.shelf.remove('favs:9');
    app.settings.mirrorFavorites = {'favs'};
    await t.pumpAndSettle();
    await t.tap(button('Add to library'));
    await t.pumpAndSettle();
    expect(s.favorited, ['9']);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Settings › Library lists imports and the favorite-on-site switch', (t) async {
    await start(t, layout: 'desktop', size: const Size(1400, 860));
    app.sources['favs'] = FavSource();
    final c = app.shelf.addCategory('Favs favorites')..imports.add(ShelfImport('favs', keep: true));
    app.shelf.categoryChanged(c);
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: SingleChildScrollView(child: LibraryPage()))));
    await t.pumpAndSettle();
    expect(find.text('Favs → Favs favorites'), findsOneWidget);
    await t.tap(find.byTooltip('Stop pulling'));
    await t.pumpAndSettle();
    expect(c.imports, isEmpty);
    await t.tap(find.descendant(of: find.widgetWithText(FieldRow, 'Adding to the library also favorites on Favs'), matching: find.byType(AppSwitch)));
    await t.pumpAndSettle();
    expect(app.settings.mirrorFavorites, {'favs'});
    await t.pumpWidget(const SizedBox());
  });

  testWidgets("deleting a title of the user's own from its page closes the page", (t) async {
    await start(t);
    await t.runAsync(() async {
      final d = Directory('${dir.path}/lib/Own')..createSync(recursive: true);
      File('${d.path}/1.png').writeAsBytesSync(const [1]);
      await app.library.scan();
    });
    final it = app.library.items.single;
    app.shelf.add(it.gallery);
    await t.pumpWidget(MaterialApp(home: Builder(builder: (c) => TextButton(onPressed: () => openDetail(c, it.gallery, item: it), child: const Text('open')))));
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('More').first);
    await t.pumpAndSettle();
    await t.tap(find.text('Delete from disk…'));
    await t.pumpAndSettle();
    await t.tap(find.text('Delete'));
    for (var i = 0; i < 20 && find.byType(DetailScreen).evaluate().isNotEmpty; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pumpAndSettle();
    }
    expect(find.byType(DetailScreen), findsNothing);
    expect(app.shelf.entries, isEmpty);
    app.library.deletions.now();
    for (var i = 0; i < 100 && app.library.deletions.pending; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await t.pump();
    }
    expect(File('${dir.path}/lib/Own/1.png').existsSync(), isFalse);
    await t.pumpWidget(const SizedBox());
  });
}
