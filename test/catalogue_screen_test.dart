import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/catalogue.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/work.dart';
import 'package:hon/sources/source.dart';
import 'package:hon/core/query.dart';
import 'package:hon/ui/browse.dart' show AllSourcesResults;
import 'package:hon/ui/catalogue_screen.dart';
import 'package:hon/ui/catalogue_title_screen.dart';
import 'package:hon/ui/kit/kit.dart' show FadeOut, FoldLink, FoldText;
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'best_versions_test.dart' show SiteLike;
import 'favorites_test.dart' show start;
import 'support/fake_catalogue.dart';

void main() {
  tearDown(() => App.testCatalogue = (_) => memoryCatalogue());

  testWidgets('a new page of the catalogue builds only its own tiles, never one already shown', (t) async {
    final titles = [for (var i = 1; i <= 150; i++) FakeTitle(i, 'Title $i')];
    App.testCatalogue = (_) => memoryCatalogue(titles);
    await start(t, size: const Size(1000, 800));
    await t.pumpWidget(MaterialApp(home: Scaffold(body: CatalogueGrid(const CatalogueQuery()))));
    await t.pumpAndSettle();
    expect(find.text('Title 1'), findsOneWidget);

    final rebuilt = <int>[];
    final built = <int>{};
    final seen = <Element>{};
    for (final e in find.byType(CatalogueTile).evaluate()) {
      seen.add(e);
    }
    debugOnRebuildDirtyWidget = (e, _) {
      if (e.widget case CatalogueTile(:final title)) {
        if (!seen.add(e)) rebuilt.add(title.id);
        built.add(title.id);
      }
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    final list = find.byType(Scrollable).first;
    for (var i = 0; i < 40 && !built.contains(150); i++) {
      await t.drag(list, const Offset(0, -600));
      await t.pumpAndSettle();
    }
    expect(built, contains(150), reason: 'scrolled through all three pages');
    expect(rebuilt, isEmpty);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets("a search shows the catalogue's titles for its words above the sources, and opens one", (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    await t.pumpWidget(MaterialApp(home: Scaffold(body: AllSourcesResults(SearchQuery(text: 'iron')))));
    await t.pumpAndSettle();
    expect(find.text('Catalogue'), findsOneWidget);
    expect(find.text('Iron Harbor'), findsOneWidget);
    expect(find.text('Moonlit Garden'), findsNothing);
    await t.tap(find.text('Iron Harbor'));
    await t.pumpAndSettle();
    expect(find.byType(CatalogueTitleScreen), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('with the catalogue off a search shows only the sources', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    app.settings.set('catalogue.on', false);
    await t.pumpWidget(MaterialApp(home: Scaffold(body: AllSourcesResults(SearchQuery(text: 'iron')))));
    await t.pumpAndSettle();
    expect(find.text('Iron Harbor'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('titles show by their English name, or the original when Settings › Browse says so', (t) async {
    App.testCatalogue = (_) => memoryCatalogue([const FakeTitle(1, 'Heungmakgaga Hwanggeum Jikjangida', english: "The Dream Job Is in the Villain's House")]);
    await start(t, size: const Size(1000, 800));
    await t.pumpWidget(MaterialApp(home: Scaffold(body: CatalogueGrid(const CatalogueQuery()))));
    await t.pumpAndSettle();
    expect(find.text("The Dream Job Is in the Villain's House"), findsOneWidget);
    app.settings.set('catalogue.names', 'original');
    await t.pumpAndSettle();
    expect(find.text('Heungmakgaga Hwanggeum Jikjangida'), findsOneWidget);
    expect(find.text("The Dream Job Is in the Villain's House"), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets("a title's page rebuilds only its buttons and copies while sources answer", (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    final sources = [
      for (var i = 0; i < 4; i++)
        _Held('s$i', [Gallery(source: 's$i', id: '1', title: 'Moonlit Garden', kind: 'series')]),
    ];
    for (final s in sources) {
      app.sources[s.id] = s;
    }
    final title = CatalogueTitle.fromMangaBaka(mbSeries(const FakeTitle(1, 'Moonlit Garden', genres: ['fantasy', 'romance'])))!;
    await t.pumpWidget(MaterialApp(home: CatalogueTitleScreen(title)));
    await t.pump();
    expect(find.text('Searching 4 sources…'), findsOneWidget);

    final rebuilt = <String>[];
    final seen = <Element>{
      for (final e in find.byWidgetPredicate((w) => w is ActionChip || w is SelectableText).evaluate()) e,
    };
    debugOnRebuildDirtyWidget = (e, _) {
      if (e.widget is ActionChip || e.widget is SelectableText) {
        if (!seen.add(e)) rebuilt.add('${e.widget.runtimeType}');
      }
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    for (final s in sources) {
      s.gate.complete();
      await t.pump();
      await t.pump();
    }
    await t.pumpAndSettle();
    expect(find.text('Searching 4 sources…'), findsNothing);
    expect(find.text('Read'), findsOneWidget, reason: 'the copies came in');
    expect(rebuilt, isEmpty);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets("a title's people are a row per role, names lined up; a row with several asks whose titles", (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    final title = CatalogueTitle.fromMangaBaka(
        mbSeries(const FakeTitle(1, 'Moonlit Garden', authors: ['kimimaro', 'Han Jiwoo'], artists: ['SAITOU Naotake', 'Han Jiwoo'])))!;
    await t.pumpWidget(MaterialApp(home: CatalogueTitleScreen(title)));
    await t.pump();
    final both = find.text('Han Jiwoo'), story = find.text('kimimaro'), art = find.text('SAITOU Naotake');
    expect(find.text('Story & Art'), findsOneWidget);
    expect(find.text('Story'), findsOneWidget);
    expect(find.text('Art'), findsOneWidget);
    expect({t.getRect(both).left, t.getRect(story).left, t.getRect(art).left}, hasLength(1), reason: 'names start in one column');
    expect(t.getRect(find.text('Story & Art')).left, t.getRect(find.text('Art')).left);
    await t.tap(art);
    await t.pumpAndSettle();
    expect(find.byType(CatalogueQueryScreen), findsOneWidget, reason: 'one name opens at once');
    await t.pageBack();
    await t.pumpAndSettle();

    final two = CatalogueTitle.fromMangaBaka(mbSeries(const FakeTitle(2, 'Iron Harbor', authors: ['kimimaro', 'Mu-Hyang'])))!;
    await t.pumpWidget(MaterialApp(home: CatalogueTitleScreen(two)));
    await t.pump();
    expect(find.text('kimimaro, Mu-⁠Hyang'), findsOneWidget);
    await t.tap(find.text('kimimaro, Mu-⁠Hyang'));
    await t.pumpAndSettle();
    await t.tap(find.text('Titles by Mu-Hyang'));
    await t.pumpAndSettle();
    expect(find.byType(CatalogueQueryScreen), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets("a long title ends beside the cover, a tap shows it all and another cuts it again", (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    const long = 'The Executed, Time-Rewound Sixth Prince Abandons His Homeland and Swears Revenge with the Guillotine Princess of a Neighboring Empire';
    final title = CatalogueTitle.fromMangaBaka(mbSeries(const FakeTitle(1, long)))!;
    await t.pumpWidget(MaterialApp(home: CatalogueTitleScreen(title)));
    await t.pump();
    final cover = t.getRect(find.byType(Image).first);
    final cut = find.byWidgetPredicate((w) => w is Text && w.data == long && (w.maxLines ?? 0) > 1);
    expect(t.widget<Text>(cut).overflow, TextOverflow.ellipsis);
    expect(t.getRect(find.textContaining('chapter')).bottom, lessThanOrEqualTo(cover.bottom), reason: 'title and facts fit beside the cover');
    await t.tap(cut);
    await t.pump();
    final whole = find.byWidgetPredicate((w) => w is SelectableText && w.data == long);
    expect(whole, findsOneWidget);
    expect(t.getRect(find.textContaining('chapter')).bottom, greaterThan(cover.bottom));
    await t.tap(whole);
    await t.pump();
    expect(cut, findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Read and Add to library share a wide row, and stack full width when they would not fit', (t) async {
    await start(t, layout: 'touch', size: const Size(640, 900), style: 'material');
    final title = CatalogueTitle.fromMangaBaka(mbSeries(const FakeTitle(1, 'Moonlit Garden')))!;
    await t.pumpWidget(MaterialApp(home: CatalogueTitleScreen(title)));
    await t.pump();
    final read = find.ancestor(of: find.byIcon(Icons.menu_book), matching: find.byType(FilledButton));
    final add = find.ancestor(of: find.text('Add to library'), matching: find.byType(FilledButton));
    expect(t.getRect(read).top, t.getRect(add).top);
    expect(t.getSize(read).height, 52);
    expect(t.getRect(add).right - t.getRect(read).left, closeTo(640 - 32, .01), reason: 'the row spans the page');

    // The test font's square glyphs: these two labels need 550 px side by side.
    t.view.physicalSize = const Size(390, 844) * t.view.devicePixelRatio;
    await t.pumpWidget(MaterialApp(home: CatalogueTitleScreen(title)));
    await t.pump();
    expect(t.getRect(add).top, greaterThan(t.getRect(read).bottom));
    expect(t.getSize(read).width, t.getSize(add).width);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets("a short title isn't cut and can't be tapped open", (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    final title = CatalogueTitle.fromMangaBaka(mbSeries(const FakeTitle(1, 'New Turn')))!;
    await t.pumpWidget(MaterialApp(home: CatalogueTitleScreen(title)));
    await t.pump();
    expect(find.ancestor(of: find.text('New Turn').last, matching: find.byType(GestureDetector)).evaluate().where((e) => (e.widget as GestureDetector).onTap != null), isEmpty);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets("a title's tags show the rows the setting says, the last fading, the rest behind More, and fold back on Less", (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    final title = CatalogueTitle.fromMangaBaka(
        mbSeries(FakeTitle(1, 'Moonlit Garden', genres: const ['action', 'drama'], tags: [for (var i = 1; i <= 30; i++) 'Tag $i'])))!;
    await t.pumpWidget(MaterialApp(home: CatalogueTitleScreen(title)));
    await t.pump();
    // The test font's glyphs are 14 px squares and a chip adds 24 of padding and 8 of gap: "Action"
    // is 116 wide, "Tag 1" 102. In the 358 px column: Action, Drama, Tag 1, then Tag 2 to Tag 4.
    expect(find.text('Tag 4'), findsOneWidget);
    expect(find.text('Tag 5'), findsNothing);
    expect(t.getRect(find.text('Tag 1')).top, t.getRect(find.text('Action')).top);
    expect(t.getRect(find.text('Tag 2')).top, greaterThan(t.getRect(find.text('Tag 1')).top));
    expect(t.getRect(find.text('Tag 4')).top, t.getRect(find.text('Tag 2')).top);
    expect(find.byType(FadeOut), findsOneWidget);
    final more = find.descendant(of: find.byType(FoldLink), matching: find.text('More'));
    await t.ensureVisible(more);
    await t.pump();
    await t.tap(more);
    await t.pump();
    expect(find.text('Tag 30'), findsOneWidget);
    expect(find.byType(FadeOut), findsNothing);
    final less = find.descendant(of: find.byType(FoldLink), matching: find.text('Less'));
    await t.ensureVisible(less);
    await t.pump();
    await t.tap(less);
    await t.pump();
    expect(find.text('Tag 5'), findsNothing);
    expect(find.text('Tag 4'), findsOneWidget);

    app.settings.set('detail.tagRows', 1.0);
    await t.pump();
    expect(find.text('Tag 1'), findsOneWidget);
    expect(find.text('Tag 2'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets("a few tags that fit show no More", (t) async {
    await start(t, layout: 'touch', size: const Size(1024, 1366), style: 'material');
    final title = CatalogueTitle.fromMangaBaka(mbSeries(const FakeTitle(1, 'Moonlit Garden', genres: ['action'], tags: ['Long Strip'])))!;
    await t.pumpWidget(MaterialApp(home: CatalogueTitleScreen(title)));
    await t.pump();
    expect(find.text('Long Strip'), findsOneWidget);
    expect(find.byType(FoldLink), findsNothing);
    expect(find.byType(FadeOut), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a description past the limit is cut at a word, opens on More and closes on Less', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    final words = List.filled(60, 'word').join(' ');
    final title = CatalogueTitle.fromJson({...CatalogueTitle.fromMangaBaka(mbSeries(const FakeTitle(1, 'Moonlit Garden')))!.toJson(), 'description': words})!;
    await t.pumpWidget(MaterialApp(home: CatalogueTitleScreen(title)));
    await t.pump();
    app.settings.set('detail.aboutLength', 100.0);
    await t.pump();
    final text = find.byWidgetPredicate((w) => w is SelectableText && (w.data ?? '').startsWith('word word'));
    expect(t.widget<SelectableText>(text).data, '${List.filled(20, 'word').join(' ')}…', reason: '100 characters end mid-word; cut at the space before');
    final more = find.descendant(of: find.byType(FoldText), matching: find.text('More'));
    await t.ensureVisible(more);
    await t.tap(more);
    await t.pump();
    expect(t.widget<SelectableText>(text).data, words);
    final less = find.descendant(of: find.byType(FoldText), matching: find.text('Less'));
    await t.ensureVisible(less);
    await t.pump();
    await t.tap(less);
    await t.pump();
    expect(t.widget<SelectableText>(text).data, endsWith('…'));
    await t.pumpWidget(const SizedBox());
  });

  test("an unnamed tab is called by its sort and what narrows it, so two on one sort read apart; a named one by its name", () {
    expect(catalogueTabName(const CatalogueTab('', CatalogueQuery(sort: CatalogueSort.topRated))), 'Top rated');
    expect(catalogueTabName(const CatalogueTab('', CatalogueQuery(sort: CatalogueSort.topRated, types: {'manhwa'}))), 'Top rated · Manhwa');
    expect(
        catalogueTabName(const CatalogueTab('', CatalogueQuery(sort: CatalogueSort.popular, types: {'manga'}, genresNot: {'romance'}))),
        'Popular all time · Manga · −Romance');
    expect(
        catalogueTabName(const CatalogueTab('',
            CatalogueQuery(sort: CatalogueSort.latestUpdates, types: {'manhua'}, genres: {'action', 'slice_of_life'}, statuses: {'completed'}))),
        'Latest updates · Manhua · Action +2');
    expect(catalogueTabName(const CatalogueTab('', CatalogueQuery(sort: CatalogueSort.newSeries, yearFrom: 2020, yearTo: 2024))), 'New series · 2020–2024');
    expect(catalogueTabName(const CatalogueTab('', CatalogueQuery(sort: CatalogueSort.az, yearFrom: 2020))), 'A–Z · ≥2020');
    expect(catalogueTabName(const CatalogueTab('  Weekend  ', CatalogueQuery(sort: CatalogueSort.topRated, types: {'manhwa'}))), 'Weekend');
  });

  testWidgets("after the filters change, the new titles' covers come in the order they're on screen, top left first", (t) async {
    // flutter_test answers every HttpClient request with 400; covers come from a real server here.
    final mock = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = mock);
    final jpg = img.encodeJpg(img.Image(width: 28, height: 40));
    final asked = <int>[];
    late HttpServer server;
    await t.runAsync(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((r) async {
        asked.add(int.parse(r.uri.pathSegments.last.split('.').first));
        r.response
          ..headers.contentType = ContentType('image', 'jpeg')
          ..add(jpg);
        await r.response.close();
      });
    });
    addTearDown(() => server.close(force: true));
    final titles = [
      for (var i = 1; i <= 60; i++) FakeTitle(i, 'Title $i', type: 'manhwa'),
      for (var i = 101; i <= 160; i++) FakeTitle(i, 'Title $i', type: 'manga'),
    ];
    final base = 'http://127.0.0.1:${server.port}';
    App.testCatalogue = (_) => MangaBaka(
          FakeFetch((uri, body) {
            final types = uri.queryParametersAll['type'] ?? const [];
            return mbSearch([for (final x in titles) if (types.contains(x.type)) x], int.parse(uri.queryParameters['page']!),
                int.parse(uri.queryParameters['limit']!), base: base);
          }).call,
          api: Uri.parse('https://api.example.test'),
          releasesApi: Uri.parse('https://releases.example.test'),
          away: false,
        );
    await start(t, size: const Size(1000, 800));
    app.covers.setLimit(1);
    Widget grid(String type) => MaterialApp(home: Scaffold(body: CatalogueGrid(CatalogueQuery(types: {type}), key: ValueKey(type))));
    Future<void> settle() async {
      for (var i = 0; i < 500 && (asked.isEmpty || app.covers.running + app.covers.waiting > 0); i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await t.pump();
      }
    }

    await t.pumpWidget(grid('manhwa'));
    await settle();
    asked.clear();
    await t.pumpWidget(grid('manga'));
    await settle();
    final shown = [
      for (final e in find.byType(CatalogueTile).evaluate())
        if (t.getRect(find.byWidget(e.widget)).overlaps(Offset.zero & const Size(1000, 800))) (e.widget as CatalogueTile).title.id
    ];
    expect(shown.length, greaterThan(6));
    final fresh = [for (final id in asked) if (id > 100) id];
    expect(fresh.take(shown.length), shown, reason: 'the titles on screen first, in reading order');
    expect(fresh, [for (var i = 0; i < fresh.length; i++) 101 + i]);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 16));
  });
}

/// Answers its search once [gate] opens.
class _Held extends SiteLike {
  _Held(String id, List<Gallery> pages) : super(id, id, pages);
  final gate = Completer<void>();
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async {
    await gate.future;
    return super.search(q, cursor: cursor, stop: stop);
  }
}
