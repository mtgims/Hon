import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/sources/source.dart';
import 'package:hon/ui/detail_screen.dart';
import 'package:hon/ui/gallery_card.dart';
import 'package:hon/ui/lists.dart';
import 'package:hon/ui/search_screen.dart';
import 'package:hon/ui/settings_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:hon/core/work.dart';

import 'shelf_ui_test.dart' show button;

class FolderSource extends Source {
  final String _id;
  FolderSource([this._id = 'folders']);
  final asked = <String>[];
  final added = <(String, String)>[];
  @override
  String get id => _id;
  @override
  String get name => 'Folders $_id';
  @override
  bool get signedIn => true;
  @override
  bool get hasFavorites => true;
  @override
  bool get canEditFavorites => true;
  @override
  bool get hasFavoriteFolders => true;
  @override
  Future<List<FavoriteFolder>> favoriteFolders() async =>
      [(id: '0', name: 'Main', count: 2), (id: '1', name: 'Later', count: 0)];
  @override
  Future<ResultPage> favorites({String? cursor, String query = '', String folder = '', Stop? stop}) async {
    asked.add(folder);
    return ResultPage([Gallery(source: id, id: 'f$folder', title: 'In folder "$folder"', pages: 3)]);
  }

  @override
  Future<bool> setFavorite(Gallery g, bool on, {String folder = ''}) async {
    added.add((g.id, folder));
    return on;
  }

  bool? fav = false;
  @override
  bool? isFavorite(Gallery g) => fav;
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async => g;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

Future<void> start(WidgetTester t, {String layout = 'desktop', Size size = const Size(1400, 860), String style = 'auto'}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.runAsync(() async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.existsSync() ? d.deleteSync(recursive: true) : null);
    app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
  });
  app.settings
    ..set('ui.layout', layout)
    ..set('ui.style', style)
    ..set('theme.animations', false);
}

void main() {
  for (final (layout, size, style) in const [
    ('desktop', Size(1400, 860), 'auto'),
    ('desktop', Size(640, 700), 'auto'),
    ('touch', Size(390, 844), 'material'),
    ('touch', Size(390, 844), 'ios'),
    ('touch', Size(1024, 1366), 'ios'),
  ]) {
    testWidgets('favorites by folder ($layout ${size.width.toInt()}px $style)', (t) async {
      await start(t, layout: layout, size: size, style: style);
      final s = app.sources['folders'] = FolderSource();
      await t.pumpWidget(const MaterialApp(home: FavoritesScreen()));
      await t.pumpAndSettle();
      expect(s.asked, ['']);
      Finder card(String title) => find.descendant(of: find.byType(GalleryCard), matching: find.text(title));
      expect(card('In folder ""'), findsOneWidget);
      await t.tap(find.byIcon(Icons.folder_outlined));
      await t.pumpAndSettle();
      expect(find.text('Main'), findsOneWidget);
      await t.tap(find.text('Later'));
      await t.pumpAndSettle();
      expect(s.asked.last, '1');
      expect(card('In folder "1"'), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('adding a favorite asks for its folder, unless turned off', (t) async {
    await start(t);
    final s = app.sources['folders'] = FolderSource();
    final g = Gallery(source: s.id, id: '5', title: 'Five', pages: 3);
    await t.pumpWidget(MaterialApp(home: DetailScreen(g)));
    await t.pumpAndSettle();
    await t.tap(button('Add to favorites'));
    await t.pumpAndSettle();
    expect(find.text('Add to which folder?'), findsOneWidget);
    await t.tap(find.text('Later'));
    await t.pumpAndSettle();
    expect(s.added, [('5', '1')]);

    await t.tap(button('Remove favorite'));
    await t.pumpAndSettle();
    expect(find.text('Add to which folder?'), findsNothing);
    expect(s.added.last, ('5', ''));

    app.settings.set('fav.askFolder', false);
    await t.tap(button('Add to favorites'));
    await t.pumpAndSettle();
    expect(find.text('Add to which folder?'), findsNothing);
    expect(s.added.last, ('5', ''));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a favorite\'s menu offers to remove it, not to add it', (t) async {
    await start(t);
    final s = app.sources['folders'] = FolderSource()..fav = true;
    final g = Gallery(source: s.id, id: '5', title: 'Five', pages: 3);
    await t.pumpWidget(MaterialApp(
        home: Scaffold(body: Builder(builder: (c) => TextButton(onPressed: () => showGalleryMenu(c, g), child: const Text('menu'))))));
    await t.tap(find.text('menu'));
    await t.pumpAndSettle();
    expect(find.text('Add to favorites'), findsNothing);
    await t.tap(find.text('Remove from favorites'));
    await t.pumpAndSettle();
    expect(s.added, [('5', '')]);
    expect(find.text('Add to which folder?'), findsNothing);

    s.fav = null;
    await t.tap(find.text('menu'));
    await t.pumpAndSettle();
    expect(find.text('Remove from favorites'), findsNothing);
    expect(find.text('Add to favorites'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('default source', (t) async {
    await start(t);
    app.sources['a'] = FolderSource('a');
    app.sources['b'] = FolderSource('b');
    final o = options.firstWhere((o) => o.key == 'search.source');
    expect(searchSource, 'a');
    lastSource = 'b';
    expect(searchSource, 'b');
    app.settings.set('search.source', 'a');
    expect(searchSource, 'a');
    expect(choicesOf(o).values, ['The one I searched last', 'All sources', 'Folders a', 'Folders b']);

    // A removed source stays chosen, so it comes back with its extension.
    app.sources.remove('a');
    expect(app.settings.s('search.source'), 'a');
    expect(searchSource, 'b');
    expect(choicesOf(o)['a'], 'a (not installed)');
    lastSource = null;
  });
}
