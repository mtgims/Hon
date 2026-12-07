import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/main.dart';
import 'package:hon/sources/source.dart';
import 'package:hon/ui/browse.dart';
import 'package:hon/ui/lists.dart';
import 'package:hon/ui/search_screen.dart';
import 'package:hon/ui/shell.dart';
import 'package:material_ui/material_ui.dart';

import 'favorites_test.dart' show start;

/// Lists one card per search, named after the feed it was asked for.
class FeedSource extends Source {
  final String _id, _name;
  final bool favs;
  FeedSource(this._id, this._name, {this.favs = false});
  final asked = <String>[];
  final texts = <String>[];
  @override
  String get id => _id;
  @override
  String get name => _name;
  @override
  bool get signedIn => true;
  @override
  bool get hasFavorites => favs;
  @override
  List<String> get languages => const ['en', 'ja'];
  @override
  Map<String, String> get feeds => const {'popular': 'Popular'};
  @override
  Map<String, String> get sorts => const {'new': 'Newest'};
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor}) async {
    asked.add(q.feed);
    texts.add(q.text);
    return ResultPage([Gallery(source: id, id: 'g${q.feed}', title: '$_name ${q.feed.isEmpty ? 'newest' : q.feed}', pages: 3)]);
  }

  @override
  Future<ResultPage> favorites({String? cursor, String query = '', String folder = ''}) async =>
      ResultPage([Gallery(source: id, id: 'fav', title: '$_name favorite', pages: 3)]);
  @override
  Gallery? parseLink(String s) => null;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// Wants its browser check passed by a person until it is asked again.
class CheckedSource extends FeedSource {
  CheckedSource() : super('c', 'Checked');
  var passed = false;
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor}) async {
    if (!passed) {
      passed = true;
      throw SourceException('c.example wants a person to pass its browser check. Open it to answer it', code: 'browserCheck', source: 'c');
    }
    return super.search(q, cursor: cursor);
  }
}

void main() {
  setUp(() => homeTab.value = sourcesTab);

  for (final (layout, size, style) in const [
    ('desktop', Size(1400, 860), 'auto'),
    ('desktop', Size(640, 700), 'auto'),
    ('touch', Size(390, 844), 'material'),
    ('touch', Size(390, 844), 'ios'),
    ('touch', Size(1024, 1366), 'ios'),
  ]) {
    testWidgets('Browse opens on Sources; pinned first, then A-Z; a source has its feeds as tabs ($layout ${size.width.toInt()}px $style)',
        (t) async {
      await start(t, layout: layout, size: size, style: style);
      final zeta = app.sources['z'] = FeedSource('z', 'Zeta');
      app.sources['a'] = FeedSource('a', 'Alpha');
      app.settings.tabs = [FeedTab('My feed', 'z', SearchQuery())];
      await t.pumpWidget(const MaterialApp(home: HomeScreen()));
      await t.pumpAndSettle();

      double y(String s) => t.getTopLeft(find.text(s)).dy;
      expect(find.text('Search all sources'), findsOneWidget);
      expect(find.text('My feed'), findsNothing, reason: 'feeds have their own section');
      expect(y('Alpha'), lessThan(y('Zeta')));
      expect(find.text('English, Japanese · Signed in'), findsNWidgets(2));
      expect(zeta.asked, isEmpty, reason: 'feeds load only when opened');

      await t.tap(find.byTooltip('Pin to the top').last);
      await t.pumpAndSettle();
      expect(app.settings.pinnedSources, ['z']);
      expect(find.text('Pinned'), findsOneWidget);
      expect(y('Zeta'), lessThan(y('Alpha')));

      await t.tap(find.text('Zeta'));
      await t.pumpAndSettle();
      expect(find.text('Zeta newest'), findsOneWidget);
      expect(find.text('Popular'), findsOneWidget);
      await t.tap(find.text('Popular'));
      await t.pumpAndSettle();
      expect(zeta.asked, ['', 'popular']);
      expect(find.text('Zeta popular'), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('where the Sources tab goes', (t) async {
    await start(t);
    final s = app.settings;
    s.tabs = [FeedTab('A', 'x', SearchQuery()), FeedTab('B', 'x', SearchQuery())];
    expect(browseTabs(), [sourcesTab], reason: 'feeds in their own section');
    expect(feedTabs(), [0, 1]);
    s.set('browse.feeds', 'tabs');
    expect(browseTabs(), [sourcesTab, 0, 1]);
    s.set('browse.sources', 'last');
    expect(browseTabs(), [0, 1, sourcesTab]);
    homeTab.value = sourcesTab;
    s.set('browse.sources', 'off');
    expect(browseTabs(), [0, 1]);
    expect(shownBrowseTab(), 0, reason: 'a hidden tab falls back to the first');
  });

  testWidgets('a source page reaches its favorites and only those', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    app.sources['z'] = FeedSource('z', 'Zeta', favs: true);
    app.sources['o'] = FeedSource('o', 'Other', favs: true);
    await t.pumpWidget(const MaterialApp(home: SourceScreen('z')));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Account'));
    await t.pumpAndSettle();
    await t.tap(find.text('Favorites'));
    await t.pumpAndSettle();
    expect(find.text('Zeta favorite'), findsOneWidget);
    expect(find.text('Other'), findsNothing, reason: 'no source switcher on a source\'s own favorites');
    expect(find.byTooltip('Back'), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  for (final (layout, size, style) in const [
    ('desktop', Size(1400, 860), 'auto'),
    ('touch', Size(390, 844), 'material'),
  ]) {
    testWidgets('one search to all sources, a row each; More opens that source\'s search ($layout)', (t) async {
      await start(t, layout: layout, size: size, style: style);
      final a = app.sources['a'] = FeedSource('a', 'Alpha'), z = app.sources['z'] = FeedSource('z', 'Zeta');
      app.settings.pinnedSources = ['z'];
      await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'cats', sort: 'new')))));
      await t.pumpAndSettle();
      expect(a.texts, ['cats']);
      expect(z.texts, ['cats']);
      expect(find.text('All sources'), findsOneWidget);
      expect(find.text('Alpha newest'), findsOneWidget);
      expect(t.getTopLeft(find.text('Zeta')).dy, lessThan(t.getTopLeft(find.text('Alpha')).dy), reason: 'pinned first');
      await t.tap(find.text('More').last);
      await t.pumpAndSettle();
      expect(a.texts, ['cats', 'cats']);
      expect(find.text('Alpha'), findsOneWidget, reason: 'the site picker names the source');
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  for (final (layout, size, style) in const [
    ('desktop', Size(1400, 860), 'auto'),
    ('touch', Size(390, 844), 'material'),
    ('touch', Size(390, 844), 'ios'),
  ]) {
    testWidgets("Browse's bar searches every source at once and remembers it ($layout $style)", (t) async {
      await start(t, layout: layout, size: size, style: style);
      final a = app.sources['a'] = FeedSource('a', 'Alpha'), z = app.sources['z'] = FeedSource('z', 'Zeta');
      app.settings.set('search.source', 'a'); // Search's default doesn't steer Browse's bar
      await t.pumpWidget(const MaterialApp(home: HomeScreen()));
      await t.pumpAndSettle();
      if (layout == 'touch') {
        await t.tap(find.text('Search all sources'));
        await t.pumpAndSettle();
        expect(find.byType(SearchScreen), findsOneWidget);
        expect(a.texts, isEmpty, reason: 'nothing runs until asked');
        await t.enterText(find.byType(TextField), 'cats');
        await t.testTextInput.receiveAction(TextInputAction.search);
      } else {
        await t.enterText(find.byType(TextField), 'cats');
        await t.testTextInput.receiveAction(TextInputAction.done);
      }
      await t.pumpAndSettle();
      expect(a.texts, ['cats']);
      expect(z.texts, ['cats']);
      expect(find.text('Alpha newest'), findsOneWidget);
      expect(find.text('Zeta newest'), findsOneWidget);
      expect(app.settings.recent.map((r) => (r.source, r.query.text)), [(allSources, 'cats')]);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  for (final (layout, size, style) in const [
    ('desktop', Size(1400, 860), 'auto'),
    ('touch', Size(390, 844), 'material'),
  ]) {
    testWidgets('feeds: their own section, or tabs in Browse ($layout)', (t) async {
      await start(t, layout: layout, size: size, style: style);
      app.sources['z'] = FeedSource('z', 'Zeta');
      app.settings.tabs = [FeedTab('My feed', 'z', SearchQuery(feed: 'popular'))];
      await t.pumpWidget(const MaterialApp(home: FeedsScreen()));
      await t.pumpAndSettle();
      expect(find.text('Zeta popular'), findsOneWidget);
      expect(find.text('Sources'), findsNothing);

      app.settings
        ..set('browse.feeds', 'tabs')
        ..set('side.feeds', false); // else in the sidebar, not on the page
      await t.pumpWidget(const MaterialApp(home: HomeScreen()));
      await t.pumpAndSettle();
      expect(find.text('My feed'), findsWidgets);
      expect(find.text('Sources'), findsWidgets);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('a source list kept as a feed can be shown, adding Feeds to the bar', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    app.sources['z'] = FeedSource('z', 'Zeta');
    app.sources['a'] = FeedSource('a', 'Alpha');
    app.settings.nav = ['library', 'home', 'settings'];
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    nav.go('home');
    await t.pumpAndSettle();
    await t.tap(find.text('Zeta'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('More'));
    await t.pumpAndSettle();
    await t.tap(find.text('Add “Newest” to Feeds'));
    await t.pumpAndSettle();
    expect(app.settings.tabs.map((x) => x.name), ['Zeta Newest']);
    await t.tap(find.text('Show'));
    await t.pumpAndSettle();
    expect(app.settings.nav, ['library', 'home', 'feeds', 'settings']);
    expect(nav.current, 'feeds');
    expect(find.text('Zeta newest'), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  for (final (layout, size, style) in const [
    ('desktop', Size(1400, 860), 'auto'),
    ('touch', Size(390, 844), 'material'),
  ]) {
    testWidgets('a check that wants a person says so where it failed, with Open ($layout)', (t) async {
      await start(t, layout: layout, size: size, style: style);
      app.sources['a'] = FeedSource('a', 'Alpha');
      final c = app.sources['c'] = CheckedSource();
      await t.pumpWidget(MaterialApp(home: SearchScreen(initial: FeedTab('', allSources, SearchQuery(text: 'cats')))));
      await t.pumpAndSettle();
      expect(find.textContaining('wants a person'), findsOneWidget);
      expect(find.text('Alpha newest'), findsOneWidget, reason: 'the others carry on');
      await t.tap(find.text('Open the check'));
      await t.pumpAndSettle();
      expect(find.text('Checked newest'), findsOneWidget);

      c.passed = false;
      await t.pumpWidget(MaterialApp(home: Scaffold(body: feedFor(FeedTab('', 'c', SearchQuery())))));
      await t.pumpAndSettle();
      expect(find.text('Open the check'), findsOneWidget);
      await t.tap(find.text('Open the check'));
      await t.pumpAndSettle();
      expect(find.text('Checked newest'), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('All sources is offered only with two sources or more', (t) async {
    await start(t);
    app.sources['a'] = FeedSource('a', 'Alpha');
    lastSource = allSources;
    expect(searchTarget, 'a');
    app.sources['z'] = FeedSource('z', 'Zeta');
    expect(searchTarget, allSources);
    expect(searchSource, 'a', reason: 'what needs one site gets the first');
    lastSource = null;
  });
}
