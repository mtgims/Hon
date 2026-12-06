import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/library.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/sources/source.dart';
import 'package:hon/ui/detail_screen.dart';
import 'package:hon/ui/gallery_card.dart';
import 'package:hon/ui/settings_screen.dart';
import 'package:material_ui/material_ui.dart';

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
  Future<Gallery> detail(Gallery g) async => g;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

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
  app.sources['plain'] = PlainSource();
}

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
    await t.tap(find.widgetWithText(FilledButton, 'OK'));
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
    expect(find.text('Categories…'), findsOneWidget);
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
}
