import 'dart:io';

import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/catalogue.dart';
import 'package:hon/core/copy_finder.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/core/work.dart';
import 'package:hon/main.dart';
import 'package:hon/sources/source.dart';
import 'package:hon/ui/beside.dart';
import 'package:hon/ui/catalogue_screen.dart';
import 'package:hon/ui/catalogue_title_screen.dart';
import 'package:hon/ui/found_titles.dart';
import 'package:hon/ui/gallery_card.dart';
import 'package:hon/ui/navigation.dart';
import 'package:hon/ui/picked_title.dart' show CopyChoice;
import 'package:hon/ui/search_screen.dart';
import 'package:hon/ui/shell.dart' show Sidebar, searchFor;
import 'package:material_ui/material_ui.dart';

import 'best_versions_test.dart' show SeriesSource, SiteLike, series, upTo;
import 'browse_test.dart' show CheckedSource;
import 'favorites_test.dart' show start;
import 'support/fake_catalogue.dart';

class _Failing extends SeriesSource {
  _Failing(String id, String name) : super(id, name, []);
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async => throw SourceException('$name is down', source: id);
}

void main() {
  tearDown(() => App.testCatalogue = (_) => memoryCatalogue());

  void sources(List<Source> l) => app.sources
    ..clear()
    ..addAll({for (final s in l) s.id: s});

  Finder panel(String text) => find.descendant(of: find.byType(PickedBody), matching: find.text(text));
  Finder copy(String site) => find.descendant(of: find.byType(CopyChoice), matching: find.textContaining(site, findRichText: true));
  Finder tile(String title) => find.descendant(of: find.byType(CatalogueTile), matching: find.text(title));
  Finder row(String title) => find.descendant(of: find.byType(GalleryCard), matching: find.text(title));

  Future<void> run(WidgetTester t, {Size size = const Size(1400, 860)}) async {
    await start(t, layout: 'desktop', size: size);
    app.settings
      ..set('versions.quality', false)
      ..set('versions.byLanguage', false);
    addTearDown(() => t.pumpWidget(const SizedBox()));
  }

  testWidgets('a click in Browse shows the title beside the covers, and only Add to library asks the sources', (t) async {
    App.testCatalogue = (_) => memoryCatalogue(titles: const [FakeTitle(1, 'Moonlit Garden'), FakeTitle(2, 'Iron Harbor')]);
    await run(t);
    final a = SiteLike('a', 'Site A', [series('a', 'Iron Harbor', numbers: upTo(3))]);
    sources([a]);
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    nav.go('home');
    await t.pumpAndSettle();
    expect(panel('Moonlit Garden'), findsOneWidget, reason: 'the first one until another is picked');

    await t.tap(tile('Iron Harbor'));
    await t.pump(kDoubleTapTimeout);
    await t.pumpAndSettle();
    expect(panel('Iron Harbor'), findsOneWidget);
    expect(find.byType(CatalogueTitleScreen), findsNothing);
    expect(a.searched, isEmpty);

    await t.tap(panel('Add to library'));
    await t.pumpAndSettle();
    expect(a.searched, isNotEmpty);
    expect(app.shelf.hasCatalogue('mangabaka:2'), isTrue);

    await t.tap(tile('Moonlit Garden'));
    await t.pump(const Duration(milliseconds: 60));
    await t.tap(tile('Moonlit Garden'));
    await t.pumpAndSettle();
    expect(find.byType(CatalogueTitleScreen), findsOneWidget);
  });

  testWidgets('without the panel, a click in Browse opens the title', (t) async {
    App.testCatalogue = (_) => memoryCatalogue(titles: const [FakeTitle(1, 'Moonlit Garden')]);
    await run(t);
    app.settings.set('browse.panel', false);
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    nav.go('home');
    await t.pumpAndSettle();
    expect(find.byType(PickedBody), findsNothing);
    await t.tap(tile('Moonlit Garden'));
    await t.pumpAndSettle();
    expect(find.byType(CatalogueTitleScreen), findsOneWidget);
  });

  testWidgets('a search of every source lists each title once; its sources are beside it, best first, and any can be used', (t) async {
    await run(t);
    sources([
      SeriesSource('a', 'Site A', [series('a', 'Solo Leveling', numbers: upTo(10)), series('a', 'Tower of God', numbers: upTo(4))]),
      SeriesSource('b', 'Site B', [series('b', 'Solo Leveling', numbers: upTo(12))]),
    ]);
    await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'solo leveling')), go: true)));
    await t.pumpAndSettle();
    expect(find.byType(FoundTitles), findsOneWidget);
    expect(row('Solo Leveling'), findsOneWidget);
    expect(row('Tower of God'), findsOneWidget);

    await t.tap(row('Solo Leveling'));
    await t.pump(kDoubleTapTimeout);
    await t.pumpAndSettle();
    expect(panel('2 sources'), findsOneWidget);
    expect(panel('12 chapters'), findsOneWidget);
    expect(t.getTopLeft(copy('Site B')).dy, lessThan(t.getTopLeft(copy('Site A')).dy), reason: 'more chapters');

    await t.tap(panel('Use this'));
    await t.pumpAndSettle();
    expect(panel('Chosen'), findsOneWidget);
    await t.tap(panel('Add to library'));
    await t.pumpAndSettle();
    expect(app.shelf.entries.keys, ['a:solo-leveling']);
  });

  testWidgets('Ctrl+click in a search of every source adds to the row clicked before, whichever copy it shows', (t) async {
    await run(t);
    sources([
      SeriesSource('a', 'Site A', [series('a', 'Solo Leveling', numbers: upTo(10)), series('a', 'Tower of God', numbers: upTo(4))]),
      SeriesSource('b', 'Site B', [series('b', 'Solo Leveling', numbers: upTo(12))]),
    ]);
    await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'solo leveling')), go: true)));
    await t.pumpAndSettle();
    await t.tap(row('Solo Leveling'));
    await t.pump(kDoubleTapTimeout);
    await t.pumpAndSettle();
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.tap(row('Tower of God'));
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);
    await t.tap(find.text('Download').first);
    await t.pumpAndSettle();
    expect({for (final d in app.downloads.tasks) d.gallery.title}, {'Solo Leveling', 'Tower of God'});
    app.downloads.tasks.clear();
  });

  testWidgets('a title found in several languages is one row, and each language has its own best copy beside it', (t) async {
    await run(t);
    app.settings.set('versions.byLanguage', true);
    sources([
      SeriesSource('a', 'Site A', [series('a', 'Solo Leveling', numbers: upTo(10))]),
      SeriesSource('b', 'Site B', [series('b', 'Solo Leveling', numbers: upTo(12))]),
      SeriesSource('c', 'Site C', [series('c', 'Solo Leveling', numbers: upTo(7), lang: 'es')]),
    ]);
    await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'solo leveling')), go: true)));
    await t.pumpAndSettle();
    expect(row('Solo Leveling'), findsOneWidget);
    expect(find.text('EN · ES'), findsOneWidget);
    await t.tap(row('Solo Leveling'));
    await t.pump(kDoubleTapTimeout);
    await t.pumpAndSettle();
    expect(copy('Site C'), findsNothing);
    expect(panel('Compare sources'), findsNothing, reason: 'it moves a title of the library');

    // One copy is a language's too.
    await t.tap(panel('Spanish  1'));
    await t.pumpAndSettle();
    expect(copy('Site C'), findsOneWidget);
    expect(copy('Site B'), findsNothing);
    expect(panel('7 chapters'), findsWidgets);
    await t.tap(panel('Add to library'));
    await t.pumpAndSettle();
    expect(app.shelf.entries.keys, ['c:solo-leveling']);
    expect(panel('Compare sources'), findsOneWidget);
  });

  testWidgets('sources that failed say so above the titles, many behind their count, with Retry or Open the check', (t) async {
    await run(t);
    sources([CheckedSource(), _Failing('x', 'Site X')]);
    await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'solo')), go: true)));
    await t.pumpAndSettle();
    expect(find.text('Site X is down'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.text('Open the check'), findsOneWidget);

    sources([for (final n in ['X', 'Y', 'Z']) _Failing(n, 'Site $n')]);
    await t.pumpWidget(MaterialApp(home: SearchScreen(key: UniqueKey(), initial: FeedTab('', allSources, SearchQuery(text: 'solo')), go: true)));
    await t.pumpAndSettle();
    expect(find.text('Site X is down'), findsNothing);
    await t.tap(find.text('3 sources failed'));
    await t.pumpAndSettle();
    expect(find.text('Site X is down'), findsOneWidget);
    expect(find.text('Site Z is down'), findsOneWidget);
  });

  testWidgets("the sidebar's search box stands in for the Search section, and keeps what was searched", (t) async {
    await run(t);
    sources([SeriesSource('a', 'Site A', [series('a', 'Solo Leveling')])]);
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    nav.go('library');
    await t.pumpAndSettle();
    final box = find.descendant(of: find.byType(Sidebar), matching: find.byType(TextField));
    expect(find.descendant(of: find.byType(Sidebar), matching: find.text('Search')), findsNothing);
    await t.enterText(box, 'solo');
    await t.testTextInput.receiveAction(TextInputAction.search);
    await t.pumpAndSettle();
    expect(nav.current, 'search');
    expect(find.text('“solo”'), findsOneWidget);
    expect(find.byType(TextField).hitTestable(), findsOneWidget, reason: 'one box for one search');
    expect(t.widget<TextField>(box).controller!.text, 'solo');

    // More words go to the search that's open, on the site picked there.
    nav.go('library');
    app.sources['b'] = SeriesSource('b', 'Site B', [series('b', 'Tower of God')]);
    searchFor(FeedTab('', 'b', SearchQuery(text: 'tower')));
    await t.pumpAndSettle();
    await t.enterText(box, 'god');
    await t.testTextInput.receiveAction(TextInputAction.search);
    await t.pumpAndSettle();
    expect(find.text('“god”'), findsOneWidget);
    expect(app.settings.recent.first.source, 'b');
    expect(row('Tower of God'), findsOneWidget);

    // The page's own field once the sidebar folds; its entry stays while it's shown.
    app.settings.set('side.mode', 'icons');
    await t.pumpAndSettle();
    expect(nav.current, 'search');
    expect(find.widgetWithText(TextField, 'god').hitTestable(), findsOneWidget);
  });

  test('a copy finder searches once, goes on with the copy chosen, and answers nothing once closed', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    app = await App.create(dataDir: dir.path, libraryDir: '${dir.path}/lib', secrets: Secrets(null), persist: false);
    app.settings
      ..set('versions.quality', false)
      ..set('versions.byLanguage', false);
    final a = SiteLike('a', 'A', [series('a', 'Iron Harbor', numbers: upTo(3))]), b = SiteLike('b', 'B', [series('b', 'Iron Harbor', numbers: upTo(8))]);
    sources([a, b]);
    final t = CatalogueTitle.fromMangaBaka(mbSeries(const FakeTitle(2, 'Iron Harbor')))!;
    final finder = CopyFinder(app.copies, away: false);
    final first = finder.copyOf(t), again = finder.copyOf(t);
    expect(finder.looking(t.key), isTrue);
    expect((await first)!.source, 'b');
    expect((await again)!.source, 'b');
    expect(a.searched.toSet().length, a.searched.length);
    finder.use(t.key, series('a', 'Iron Harbor'));
    expect((await finder.copyOf(t))!.source, 'a');
    finder.dispose();

    final closed = CopyFinder(app.copies, away: false), waiting = closed.copyOf(t);
    closed.dispose();
    expect(await waiting, isNull);
  });
}
