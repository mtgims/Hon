import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/blacklist.dart';
import 'package:hon/core/catalogue.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/work.dart';
import 'package:hon/sources/source.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/ui/browse.dart' show AllSourcesResults;
import 'package:hon/ui/best_versions.dart';
import 'package:hon/ui/catalogue_screen.dart';
import 'package:hon/ui/catalogue_title_screen.dart';
import 'package:hon/ui/gallery_card.dart' show GalleryCard;
import 'package:hon/ui/search_screen.dart';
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
    App.testCatalogue = (_) => memoryCatalogue(titles: titles);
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

  Future<_Counting> searching(WidgetTester t, {String layout = 'touch', Size size = const Size(390, 844), List<Gallery> items = const [], bool fails = false}) async {
    await start(t, layout: layout, size: size, style: 'material');
    final a = _Counting('a', items, fails: fails);
    app.sources
      ..clear()
      ..addAll({'a': a, 'b': _Counting('b', const [], fails: fails)});
    return a;
  }

  Future<void> search(WidgetTester t, String words) async {
    await t.enterText(find.byType(TextField).first, words);
    await t.testTextInput.receiveAction(TextInputAction.search);
    await t.pumpAndSettle();
  }

  for (final (layout, size) in const [('touch', Size(390, 844)), ('desktop', Size(1400, 860))]) {
    testWidgets('a search looks on the sources or in the catalogue, and going between them asks nothing twice ($layout)', (t) async {
      final a = await searching(t, layout: layout, size: size, items: [Gallery(source: 'a', id: '1', title: 'Iron Kettle', kind: 'series')]);
      await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery()), focus: true)));
      await t.pumpAndSettle();
      if (layout == 'desktop') expect(find.text('Search all sources'), findsOneWidget);
      await search(t, 'iron');
      expect(find.text('Iron Kettle'), findsWidgets);
      expect(find.text('Iron Harbor'), findsNothing, reason: "the sources' results are only theirs");
      final asked = a.searches.length;

      final before = t.getRect(find.text('Catalogue'));
      await t.tap(find.text('Catalogue'));
      await t.pumpAndSettle();
      expect(t.getRect(find.text('Catalogue')), before);
      if (layout == 'desktop') expect(find.text('Search the catalogue'), findsOneWidget);
      expect(find.text('Iron Harbor'), findsWidgets);
      expect(find.text('Iron Kettle'), findsNothing);
      expect(find.text('All sources'), findsNothing);

      await t.tap(find.text('My sources'));
      await t.pumpAndSettle();
      expect(find.text('Iron Kettle'), findsWidgets);
      expect(a.searches, hasLength(asked), reason: 'its results were kept');

      await t.tap(find.text('Catalogue'));
      await t.pumpAndSettle();
      await search(t, 'moonlit');
      expect(find.text('Moonlit Garden'), findsWidgets);
      expect(a.searches, hasLength(asked));
      expect(app.settings.recent.map(describe).first, 'Catalogue: moonlit');
      await t.tap(find.text('My sources'));
      await t.pumpAndSettle();
      expect(a.searches.last, 'moonlit', reason: 'other words are asked for');
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('a recent search of the catalogue looks there again, and does not make it where the next search goes', (t) async {
    final a = await searching(t);
    app.settings.recent = [FeedTab('', catalogueSource, SearchQuery(text: 'iron'))];
    await t.pumpWidget(const MaterialApp(home: SearchScreen()));
    await t.pumpAndSettle();
    await t.tap(find.text('Catalogue: iron'));
    await t.pumpAndSettle();
    expect(find.text('Iron Harbor'), findsOneWidget);
    expect(a.searches, isEmpty);
    expect(searchTarget, isNot(catalogueSource));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a search of all sources that finds nothing offers the catalogue, for the same words', (t) async {
    await searching(t);
    await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'iron')))));
    await t.pumpAndSettle();
    expect(find.text('Nothing found'), findsOneWidget, reason: 'said once, not for each source');
    await t.tap(find.widgetWithText(FilledButton, 'Search the catalogue'));
    await t.pumpAndSettle();
    await t.tap(find.text('Iron Harbor'));
    await t.pumpAndSettle();
    expect(find.byType(CatalogueTitleScreen), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the catalogue is not offered when a source has something, hidden or not, or when all of them failed', (t) async {
    Future<void> none(String why) async {
      await t.pumpWidget(MaterialApp(home: SearchScreen(key: UniqueKey(), initial: FeedTab('', allSources, SearchQuery(text: 'iron')))));
      await t.pumpAndSettle();
      expect(find.text('Search the catalogue'), findsNothing, reason: why);
      await t.pumpWidget(const SizedBox());
    }

    await searching(t, items: [Gallery(source: 'a', id: '1', title: 'Iron Kettle', kind: 'series')]);
    await none('found');
    app.settings.rules = [BlRule(field: BlField.title, pattern: 'Iron Kettle')];
    await none('hidden');
    await searching(t, fails: true);
    await none('failed');
  });

  // Covers are 7:10 unless changed: the title is on that part of the card, under it or nowhere.
  for (final (layout, where) in [('', 'over'), ('cover', 'under'), ('list', 'under'), ('bare', 'none')]) {
    testWidgets("a search's covers and Similar follow the layout: ${layout.isEmpty ? 'default' : layout}", (t) async {
      App.testCatalogue = (_) => memoryCatalogue(similar: const [FakeTitle(20, 'Harbor Lights')]);
      await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
      app.sources['s'] = _Held('s', [Gallery(source: 's', id: '1', title: 'Iron Kettle', kind: 'series')])..gate.complete();
      if (layout.isNotEmpty) app.settings.set('grid.layout', layout);

      void check(Type type, String name) {
        final card = find.byType(type), title = find.descendant(of: card, matching: find.text(name));
        expect(card, findsOneWidget, reason: name);
        final edge = t.widget<Material>(find.descendant(of: card, matching: find.byType(Material)).first).shape! as RoundedRectangleBorder;
        expect(edge.side, BorderSide.none, reason: '$name: no line round a cover');
        final r = t.getRect(card), coverEnds = r.top + r.width * 10 / 7;
        expect(r.bottom, where == 'under' ? greaterThan(coverEnds + 20) : moreOrLessEquals(coverEnds, epsilon: 1), reason: name);
        if (where == 'none') return expect(title, findsNothing);
        expect(t.getRect(title).center.dy, where == 'over' ? lessThan(coverEnds) : greaterThan(coverEnds), reason: name);
      }

      await t.pumpWidget(MaterialApp(home: Scaffold(body: AllSourcesResults(SearchQuery(text: 'iron')))));
      await t.pumpAndSettle();
      check(GalleryCard, 'Iron Kettle');

      await t.pumpWidget(MaterialApp(home: CatalogueTitleScreen(CatalogueTitle.fromMangaBaka(mbSeries(const FakeTitle(1, 'Moonlit Garden')))!)));
      await t.pumpAndSettle();
      await t.tap(find.text('Similar'));
      await t.pumpAndSettle();
      check(CatalogueTile, 'Harbor Lights');
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('with the catalogue off a search has only the sources', (t) async {
    await searching(t);
    app.settings.set('catalogue.on', false);
    await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'iron')))));
    await t.pumpAndSettle();
    expect(find.text('My sources'), findsNothing);
    expect(find.text('Search the catalogue'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('titles show by their English name, or the original when Settings › Browse says so', (t) async {
    App.testCatalogue = (_) => memoryCatalogue(titles: [const FakeTitle(1, 'Heungmakgaga Hwanggeum Jikjangida', english: "The Dream Job Is in the Villain's House")]);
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
    await t.tap(find.textContaining('Versions', findRichText: true).first);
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
  testWidgets("a title's people show under it, and in its details a row per role, names lined up; several ask whose titles", (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    final title = CatalogueTitle.fromMangaBaka(
        mbSeries(const FakeTitle(1, 'Moonlit Garden', authors: ['kimimaro', 'Han Jiwoo'], artists: ['SAITOU Naotake', 'Han Jiwoo'])))!;
    await t.pumpWidget(MaterialApp(home: CatalogueTitleScreen(title)));
    await t.pump();
    expect(find.text('kimimaro, Han\u00A0Jiwoo, SAITOU\u00A0Naotake'), findsOneWidget, reason: 'everyone, once, under the title');
    final both = find.text('Han\u00A0Jiwoo'), story = find.text('kimimaro'), art = find.text('SAITOU\u00A0Naotake');
    await t.ensureVisible(art);
    await t.pump();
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
    await t.pumpWidget(const SizedBox());
    await t.pumpWidget(MaterialApp(home: CatalogueTitleScreen(two)));
    await t.pump();
    final line = find.text('kimimaro, Mu-\u2060Hyang', skipOffstage: false);
    expect(line, findsNWidgets(2), reason: 'under the title, and as the story row');
    await t.tap(line.hitTestable().first);
    await t.pumpAndSettle();
    await t.tap(find.text('Titles by Mu-Hyang'));
    await t.pumpAndSettle();
    expect(find.byType(CatalogueQueryScreen), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a long title is cut to the title lines, a tap shows it all and another cuts it again', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    const long = 'The Executed, Time-Rewound Sixth Prince Abandons His Homeland and Swears Revenge with the Guillotine Princess of a Neighboring Empire';
    final title = CatalogueTitle.fromMangaBaka(mbSeries(const FakeTitle(1, long)))!;
    await t.pumpWidget(MaterialApp(home: CatalogueTitleScreen(title)));
    await t.pump();
    Finder cut(int lines) => find.byWidgetPredicate((w) => w is Text && w.data == long && w.maxLines == lines && w.overflow == TextOverflow.ellipsis);
    final whole = find.byWidgetPredicate((w) => w is SelectableText && w.data == long);
    double figures() => t.getRect(find.textContaining('chapters', findRichText: true)).top;
    expect(cut(3), findsOneWidget);
    expect(whole, findsNothing);
    final folded = figures();
    await t.tap(cut(3));
    await t.pump();
    expect(whole, findsOneWidget);
    expect(figures(), greaterThan(t.getRect(whole).bottom), reason: 'the cover grows to hold it, the figures come after it');
    expect(figures(), greaterThan(folded));
    await t.tap(whole);
    await t.pump(const Duration(seconds: 1));
    expect(cut(3), findsOneWidget);
    expect(figures(), folded);
    await t.pumpWidget(const SizedBox());

    app.settings.set('detail.titleLines', 1.0);
    await t.pumpWidget(MaterialApp(home: CatalogueTitleScreen(title)));
    await t.pump();
    expect(cut(1), findsOneWidget);
    await t.pumpWidget(const SizedBox());

    final short = CatalogueTitle.fromMangaBaka(mbSeries(const FakeTitle(2, 'Moonlit Garden')))!;
    app.settings.set('detail.titleLines', 3.0);
    await t.pumpWidget(MaterialApp(home: CatalogueTitleScreen(short)));
    await t.pump();
    expect(find.byWidgetPredicate((w) => w is SelectableText && w.data == 'Moonlit Garden'), findsOneWidget, reason: 'one that fits can be selected right away');
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a title partly read says where Read goes on, also right after reading', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    final series = Gallery(source: 'a', id: '1', title: 'Moonlit Garden', kind: 'series', chapters: [
      for (var i = 1; i <= 3; i++) Chapter(id: 'c$i', title: 'Chapter $i', number: i.toDouble(), pages: 4),
    ]);
    app.sources
      ..clear()
      ..['a'] = SiteLike('a', 'A', [series]);
    final title = CatalogueTitle.fromMangaBaka(mbSeries(const FakeTitle(1, 'Moonlit Garden')))!;
    await t.pumpWidget(MaterialApp(home: CatalogueTitleScreen(title)));
    await t.pumpAndSettle();
    expect(find.text('Read'), findsOneWidget);
    app.history.record(series.chapterOf(series.chapters[1]), 2);
    await t.pumpAndSettle();
    expect(find.text('Read'), findsNothing);
    expect(find.textContaining('Continue', findRichText: true), findsOneWidget);
    expect(find.textContaining('Chapter 2', findRichText: true), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  for (final add in [true, false]) {
    testWidgets('a better copy found later takes over from no copy ${add ? 'in the library' : 'being read'}', (t) async {
      await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
      Gallery copy(String source, int chapters) => Gallery(source: source, id: '1', title: 'Moonlit Garden', kind: 'series', chapters: [
        for (var i = 1; i <= chapters; i++) Chapter(id: '$source$i', title: 'Chapter $i', number: i.toDouble(), pages: 4),
      ]);
      final few = copy('a', 3), late = _Held('b', [copy('b', 30)]);
      app.sources
        ..clear()
        ..['a'] = SiteLike('a', 'A', [few])
        ..['b'] = late;
      final title = CatalogueTitle.fromMangaBaka(mbSeries(const FakeTitle(1, 'Moonlit Garden')))!;
      await t.pumpWidget(MaterialApp(home: CatalogueTitleScreen(title)));
      await t.pump(const Duration(seconds: 1));
      await t.pump(const Duration(seconds: 1));
      if (add) {
        await t.tap(find.byTooltip('Add to library'));
        await t.pump(const Duration(seconds: 1));
        expect(app.shelf.entries.keys, [few.seriesKey]);
      }
      app.history.record(few.chapterOf(few.chapters[1]), 2);
      late.gate.complete();
      await t.pumpAndSettle();
      await t.tap(find.textContaining('Versions', findRichText: true).first);
      await t.pumpAndSettle();
      expect(t.widgetList<CopyRow>(find.byType(CopyRow)).map((r) => r.gallery.source), ['b', 'a'], reason: 'the later copy is the best');
      expect(find.textContaining('Chapter 2', findRichText: true), findsOneWidget);
      expect(find.byTooltip(add ? 'In library' : 'Add to library'), findsOneWidget);
      if (!add) {
        await t.tap(find.byTooltip('Add to library'));
        await t.pumpAndSettle();
        expect(app.shelf.entries.keys, [few.seriesKey], reason: 'the copy being read is the one added');
      }
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('adding a title covers no button with a message: its button shows it', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    app.sources
      ..clear()
      ..['a'] = SiteLike('a', 'A', [Gallery(source: 'a', id: '1', title: 'Moonlit Garden', kind: 'series')]);
    final title = CatalogueTitle.fromMangaBaka(mbSeries(const FakeTitle(1, 'Moonlit Garden')))!;
    await t.pumpWidget(MaterialApp(home: CatalogueTitleScreen(title)));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Add to library'));
    await t.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
    expect(find.byTooltip('In library'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Read spans the row beside the library button, which shows its name when there is room', (t) async {
    await start(t, layout: 'touch', size: const Size(900, 900), style: 'material');
    final title = CatalogueTitle.fromMangaBaka(mbSeries(const FakeTitle(1, 'Moonlit Garden')))!;
    await t.pumpWidget(MaterialApp(home: CatalogueTitleScreen(title)));
    await t.pump();
    final read = find.ancestor(of: find.byIcon(Icons.menu_book), matching: find.byType(FilledButton));
    final add = find.ancestor(of: find.text('Add to library'), matching: find.byType(FilledButton));
    expect(t.getRect(read).top, t.getRect(add).top);
    expect(t.getSize(read).height, 52);
    expect(t.getRect(read).width, greaterThan(t.getRect(add).width));

    // The test font's square glyphs: the label needs more than a phone has beside Read.
    t.view.physicalSize = const Size(390, 844) * t.view.devicePixelRatio;
    await t.pumpWidget(MaterialApp(home: CatalogueTitleScreen(title)));
    await t.pump();
    expect(find.text('Add to library'), findsNothing);
    final icon = find.byTooltip('Add to library');
    expect(t.getRect(icon).top, t.getRect(read).top);
    expect(t.getSize(icon), const Size(52, 52));
    expect(t.getRect(read).left, 20);
    expect(t.getRect(icon).right, 390 - 20);
    expect(t.takeException(), isNull);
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
    final more = find.descendant(of: find.byType(FoldLink), matching: find.byTooltip('More'));
    await t.ensureVisible(more);
    await t.pump();
    await t.tap(more);
    await t.pump();
    expect(find.text('Tag 30'), findsOneWidget);
    expect(find.byType(FadeOut), findsNothing);
    final less = find.descendant(of: find.byType(FoldLink), matching: find.byTooltip('Less'));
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
    final more = find.descendant(of: find.byType(FoldText), matching: find.byTooltip('More'));
    await t.ensureVisible(more);
    await t.tap(more);
    await t.pump();
    expect(t.widget<SelectableText>(text).data, words);
    final less = find.descendant(of: find.byType(FoldText), matching: find.byTooltip('Less'));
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

class _Counting extends SiteLike {
  _Counting(String id, this.items, {this.fails = false}) : super(id, 'Site $id', items);
  final List<Gallery> items;
  final bool fails;
  final searches = <String>[];
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async {
    searches.add(q.text);
    if (fails) throw const SocketException('No route to host');
    return ResultPage(items);
  }
}
