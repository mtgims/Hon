import 'dart:async';

import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/extensions/extension_source.dart';
import 'package:hon/main.dart';
import 'package:hon/sources/source.dart';
import 'package:hon/ui/best_versions.dart' show BestCard;
import 'package:hon/ui/browse.dart';
import 'package:hon/ui/widgets.dart' show Watch;
import 'package:hon/ui/gallery_card.dart' show GalleryCard;
import 'package:hon/ui/kit/kit.dart';
import 'package:hon/ui/lists.dart';
import 'package:hon/ui/search_screen.dart';
import 'package:hon/ui/shell.dart';
import 'package:material_ui/material_ui.dart';

import 'favorites_test.dart' as favorites show start;
import 'package:hon/core/work.dart';
import 'package:hon/ui/navigation.dart';

/// Lists one card per search, named after the feed it was asked for.
class FeedSource extends Source {
  final String _id, _name;
  final bool favs;
  final List<String> langs;
  FeedSource(this._id, this._name, {this.favs = false, this.langs = const ['en', 'ja']});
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
  List<String> get languages => langs;
  @override
  Map<String, String> get feeds => const {'popular': 'Popular'};
  @override
  Map<String, String> get sorts => const {'new': 'Newest'};
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async {
    asked.add(q.feed);
    texts.add(q.text);
    return ResultPage([Gallery(source: id, id: 'g${q.feed}', title: '$_name ${q.feed.isEmpty ? 'newest' : q.feed}', pages: 3)]);
  }

  @override
  Future<ResultPage> favorites({String? cursor, String query = '', String folder = '', Stop? stop}) async =>
      ResultPage([Gallery(source: id, id: 'fav', title: '$_name favorite', pages: 3)]);
  @override
  Gallery? parseLink(String s) => null;
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// Answers only when the test lets it, counting how many search at the same time.
class HeldSource extends FeedSource {
  HeldSource(String id, this.held, {this.title}) : super(id, 'Held $id');
  final String? title;
  final List<Completer<void>> held;
  static var running = 0, most = 0;
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async {
    running++;
    if (running > most) most = running;
    final c = Completer<void>();
    held.add(c);
    await c.future;
    running--;
    return ResultPage([Gallery(source: id, id: 'g', title: title ?? '$name result', pages: 3)]);
  }
}

/// Wants its browser check passed by a person until it is asked again.
class CheckedSource extends FeedSource {
  CheckedSource() : super('c', 'Checked');
  var passed = false;
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async {
    if (!passed) {
      passed = true;
      throw SourceException('c.example wants a person to pass its browser check. Open it to answer it', code: 'browserCheck', source: 'c');
    }
    return super.search(q, cursor: cursor);
  }
}


/// Most of these are about the sources, which the catalogue comes before unless Browse is set to
/// open on them.
Future<void> start(WidgetTester t, {String layout = 'desktop', Size size = const Size(1400, 860), String style = 'auto'}) async {
  await favorites.start(t, layout: layout, size: size, style: style);
  app.settings.set('browse.openOn', 'sources');
}

/// In a list: a wide desktop has the picked title beside it too.
Finder listed(String title) => find.descendant(of: find.byType(GalleryCard), matching: find.text(title));

void main() {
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
      expect(find.text('English +1'), findsNWidgets(2));
      expect(find.byTooltip('Signed in'), findsNWidgets(2));
      expect(zeta.asked, isEmpty, reason: 'feeds load only when opened');

      // Pin is in the row's menu, not a button on every row.
      expect(find.byTooltip('Pin to the top'), findsNothing);
      if (layout == 'desktop') {
        await t.tap(find.text('Zeta'), buttons: kSecondaryButton);
      } else {
        await t.longPress(find.text('Zeta'));
      }
      await t.pumpAndSettle();
      await t.tap(find.text('Pin to the top'));
      await t.pumpAndSettle();
      expect(app.settings.pinnedSources, ['z']);
      expect(find.text('Pinned'), findsOneWidget);
      expect(y('Zeta'), lessThan(y('Alpha')));

      await t.tap(find.text('Zeta'));
      await t.pumpAndSettle();
      expect(listed('Zeta newest'), findsOneWidget);
      expect(find.text('Popular'), findsOneWidget);
      await t.tap(find.text('Popular'));
      await t.pumpAndSettle();
      expect(zeta.asked, ['', 'popular']);
      expect(listed('Zeta popular'), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  for (final (layout, size, style) in const [
    ('desktop', Size(1400, 860), 'auto'),
    ('touch', Size(390, 844), 'material'),
    ('touch', Size(390, 844), 'ios'),
  ]) {
    testWidgets('many sources stay compact: one line each, your languages, recent ones on top ($layout $style)', (t) async {
      await start(t, layout: layout, size: size, style: style);
      app.sources['md'] = FeedSource('md', 'ManyDex', langs: const ['en', 'ja', 'ko', 'zh', 'es', 'fr', 'de', 'pt-BR', 'ru', 'it', 'id', 'vi']);
      app.sources['k'] = FeedSource('k', 'Korean Only', langs: const ['ko']);
      app.sources['g'] = FeedSource('g', 'Galleries', langs: const []);
      await t.pumpWidget(const MaterialApp(home: HomeScreen()));
      await t.pumpAndSettle();
      double y(String s) => t.getTopLeft(find.text(s)).dy;
      double h(String s) => t.getSize(find.ancestor(of: find.text(s), matching: find.byType(FieldRow)).first).height;

      expect(find.text('English +11'), findsOneWidget);
      expect(h('ManyDex'), h('Korean Only'), reason: 'a dozen languages take no more room than one');
      expect(languageName('pt-BR'), 'Portuguese (Brazil)');

      await t.tap(find.text('All languages'));
      await t.pumpAndSettle();
      final korean = find.descendant(of: find.byType(Dialog), matching: find.text('Korean'));
      await t.ensureVisible(korean);
      await t.pumpAndSettle();
      await t.tap(korean);
      await t.pumpAndSettle();
      await t.tap(find.text('Done'));
      await t.pumpAndSettle();
      expect(app.settings.browseLanguages, ['ko']);
      expect(find.text('English +11'), findsNothing);
      expect(find.text('Korean +11'), findsOneWidget, reason: 'your language first');
      expect(find.text('Galleries'), findsOneWidget, reason: 'a source naming no language stays');
      app.settings.browseLanguages = ['en'];
      await t.pumpAndSettle();
      expect(find.text('Korean Only'), findsNothing);

      app.settings.browseLanguages = [];
      await t.tap(find.text('ManyDex'));
      await t.pumpAndSettle();
      Navigator.of(t.element(find.byType(SourceScreen))).pop();
      await t.pumpAndSettle();
      expect(app.settings.sourceUse['md']?.count, 1);
      expect(find.text('Recent'), findsOneWidget);
      expect(y('ManyDex'), lessThan(y('Galleries')));

      app.settings.set('browse.recent', 0.0);
      await t.pumpAndSettle();
      expect(find.text('Recent'), findsNothing);
      expect(y('Galleries'), lessThan(y('ManyDex')), reason: 'by name');
      app.settings.set('browse.sort', 'most');
      await t.pumpAndSettle();
      expect(y('ManyDex'), lessThan(y('Galleries')));
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('hundreds of sources: Browse builds only the rows on screen, and scrolling reaches the last', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    for (var i = 0; i < 200; i++) {
      final n = 'Site ${i.toString().padLeft(3, '0')}';
      app.sources[n] = FeedSource(n, n);
    }
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    nav.go('home');
    await t.pumpAndSettle();
    final rows = find.textContaining(RegExp(r'^Site \d+$'), skipOffstage: false);
    expect(rows.evaluate().length, lessThan(30));
    await t.scrollUntilVisible(find.text('Site 199'), 600, scrollable: find.byType(Scrollable).last);
    expect(rows.evaluate().length, lessThan(30));
  });

  testWidgets('all sources search a few at a time, and every one gets its turn', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    final held = <Completer<void>>[];
    HeldSource.running = 0;
    HeldSource.most = 0;
    app.sources.clear();
    for (var i = 0; i < 9; i++) {
      app.sources['s$i'] = HeldSource('s$i', held);
    }
    app.copies.atOnce = 2;
    app.settings.set('versions.show', false);
    await t.pumpWidget(MaterialApp(home: Scaffold(body: AllSourcesResults(SearchQuery(text: 'x')))));
    await t.pump();
    expect(held.length, 2);
    while (held.any((c) => !c.isCompleted)) {
      for (final c in [...held.where((c) => !c.isCompleted)]) {
        c.complete();
      }
      await t.pump();
      await t.pump();
    }
    expect(held.length, 9, reason: 'each source searched once');
    expect(HeldSource.most, 2);
    await t.pumpWidget(const SizedBox());
  });

  // Under the reader, every answer rebuilt the rows of results: swipes were slow until the last
  // source answered.
  testWidgets('answers that come in while the search is covered show once it does, not before', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    final held = <Completer<void>>[];
    app.sources
      ..clear()
      ..['s0'] = HeldSource('s0', held);
    app.settings.set('versions.show', false);
    final nav = GlobalKey<NavigatorState>();
    await t.pumpWidget(MaterialApp(navigatorKey: nav, home: Scaffold(body: AllSourcesResults(SearchQuery(text: 'x')))));
    await t.pump();
    unawaited(nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => const ColoredBox(color: Colors.black))));
    await t.pumpAndSettle();
    held.single.complete();
    await t.pump();
    await t.pump();
    expect(find.text('Held s0 result', skipOffstage: false), findsNothing, reason: 'not rebuilt while covered');
    nav.currentState!.pop();
    await t.pumpAndSettle();
    expect(find.text('Held s0 result'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a covered search with Best versions builds nothing as answers come in, then each new card once', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    final held = <Completer<void>>[];
    app.sources
      ..clear()
      ..['s0'] = HeldSource('s0', held)
      ..['s1'] = HeldSource('s1', held);
    final nav = GlobalKey<NavigatorState>();
    await t.pumpWidget(MaterialApp(navigatorKey: nav, home: Scaffold(body: AllSourcesResults(SearchQuery(text: 'x')))));
    await t.pump();
    unawaited(nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => const ColoredBox(color: Colors.black))));
    await t.pumpAndSettle();
    final built = <String, int>{};
    var underCover = 0;
    debugOnRebuildDirtyWidget = (e, _) {
      if (e.widget case GalleryCard(key: ValueKey(:final String value))) built[value] = (built[value] ?? 0) + 1;
      if (e.widget is Watch) underCover++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    for (final c in [...held]) {
      c.complete();
      await t.pump();
      await t.pump();
    }
    expect(underCover, 0, reason: 'nothing under the cover is built');
    expect(built, isEmpty);
    nav.currentState!.pop();
    await t.pumpAndSettle();
    expect(built, {for (final id in ['s0', 's1']) Gallery(source: id, id: 'g', title: '').key: 1});
    await t.pumpWidget(const SizedBox());
  });

  testWidgets("one source's answer rebuilds its own row, not the rows of sources that answered before", (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    final held = <Completer<void>>[];
    app.sources
      ..clear()
      ..['s0'] = HeldSource('s0', held)
      ..['s1'] = HeldSource('s1', held);
    app.settings.set('versions.show', false);
    await t.pumpWidget(MaterialApp(home: Scaffold(body: AllSourcesResults(SearchQuery(text: 'x')))));
    await t.pump();
    held[0].complete();
    await t.pump(const Duration(milliseconds: 200));
    expect(find.text('Held s0 result'), findsOneWidget);
    final first = Gallery(source: 's0', id: 'g', title: '').key;
    var rebuilt = 0;
    debugOnRebuildDirtyWidget = (e, _) {
      if (e.widget case GalleryCard(key: ValueKey(:final value)) when value == first) rebuilt++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    held[1].complete();
    await t.pump(const Duration(milliseconds: 200));
    expect(find.text('Held s1 result'), findsOneWidget);
    expect(rebuilt, 0, reason: "s0's card is left alone");
    await t.pumpWidget(const SizedBox());
  });

  testWidgets("a new Best versions row leaves the sources' rows alone", (t) async {
    await start(t, layout: 'touch', size: const Size(390, 1600), style: 'material');
    final held = <Completer<void>>[];
    app.sources
      ..clear()
      ..['s0'] = HeldSource('s0', held, title: 'Iron Harbor')
      ..['s1'] = HeldSource('s1', held, title: 'Iron Harbor');
    await t.pumpWidget(MaterialApp(home: Scaffold(body: AllSourcesResults(SearchQuery(text: 'harbor')))));
    await t.pump();
    held[0].complete();
    await t.pump(const Duration(milliseconds: 200));
    final first = Gallery(source: 's0', id: 'g', title: '').key;
    expect(find.byKey(ValueKey(first)), findsOneWidget);
    expect(find.byType(BestCard), findsNothing);
    var rebuilt = 0;
    debugOnRebuildDirtyWidget = (e, _) {
      if (e.widget case GalleryCard(key: ValueKey(:final value)) when value == first) rebuilt++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    held[1].complete();
    await t.pumpAndSettle();
    expect(find.byType(BestCard), findsOneWidget);
    expect(rebuilt, 0, reason: "s0's card is left alone");
    await t.pumpWidget(const SizedBox());
  });

  // Sites set cookies on most answers; each one rebuilt the whole search and its Best versions
  // under the reader, so swipes stuttered while the search went on.
  testWidgets("a site's cookies don't rebuild the search under the reader", (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    app.sources
      ..clear()
      ..['a'] = FeedSource('a', 'Alpha')
      ..['b'] = FeedSource('b', 'Beta');
    final id = (await t.runAsync(() => app.extensions.installCode(r'''
var extension = {
  manifest: { id: 'cookie.site', name: 'Cookies', version: '1.0.0', api: 1, hosts: ['example.com'], login: { cookies: ['sid'] } },
  search(q, cursor) { return { items: [] }; },
  item(id) { return { id: id, title: id }; },
};
''')))!;
    app.settings.nav = ['home', 'library'];
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    openBrowseSearch(FeedTab('', allSources, SearchQuery(text: 'x')));
    // Its search runs on an isolate, so the search page never settles.
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    final search = t.element(find.byType(SearchScreen));
    unawaited(Navigator.of(search, rootNavigator: true).push(MaterialPageRoute<void>(builder: (_) => const ColoredBox(color: Colors.black))));
    await t.pump();
    await t.pump(const Duration(seconds: 1));

    Widget results() => find.byType(AllSourcesResults, skipOffstage: false).evaluate().single.widget;
    final before = results();
    (app.sources[id] as ExtensionSource).ext.addCookies('https://example.com/', [{'name': 'session', 'value': '1'}]);
    await t.pump(const Duration(seconds: 3));
    expect(identical(results(), before), isTrue, reason: 'not rebuilt by a cookie nobody sees');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('opening sources is not remembered with history off', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    app.sources['z'] = FeedSource('z', 'Zeta');
    app.settings.set('priv.history', false);
    await t.pumpWidget(const MaterialApp(home: SourceScreen('z')));
    await t.pumpAndSettle();
    expect(app.settings.sourceUse, isEmpty);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Browse search finds sources by name (touch: a suggestion; desktop: the list narrows)', (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    app.sources['z'] = FeedSource('z', 'Zeta');
    app.sources['a'] = FeedSource('a', 'Alpha');
    await t.pumpWidget(const MaterialApp(home: HomeScreen()));
    await t.pumpAndSettle();
    await t.tap(find.text('Search all sources'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).first, 'zet');
    await t.pumpAndSettle();
    await t.tap(find.text('Open Zeta'));
    await t.pumpAndSettle();
    expect(find.text('Zeta newest'), findsOneWidget);
    await t.pumpWidget(const SizedBox());

    app.settings.set('ui.layout', 'desktop');
    t.view.physicalSize = const Size(1400, 860);
    await t.pumpWidget(const MaterialApp(home: HomeScreen()));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).first, 'alp');
    await t.pumpAndSettle();
    expect(find.text('Alpha'), findsOneWidget);
    expect(find.text('Zeta'), findsNothing);
    await t.enterText(find.byType(TextField).first, 'qqq');
    await t.pumpAndSettle();
    expect(find.textContaining('Press Enter to search all sources'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    expect(nav.browseTyped.value, '', reason: 'cleared when Browse goes');
  });

  testWidgets('where the Sources tab goes', (t) async {
    await start(t);
    final s = app.settings;
    s.tabs = [FeedTab('A', 'x', SearchQuery()), FeedTab('B', 'x', SearchQuery())];
    final catalogue = [for (var i = 0; i < 6; i++) Navigation.catalogueTab(i)];
    expect(browseTabs(), [...catalogue, Navigation.sourcesTab], reason: 'the catalogue comes first');
    s.set('catalogue.on', false);
    expect(browseTabs(), [Navigation.sourcesTab], reason: 'feeds in their own section');
    expect(feedTabs(), [0, 1]);
    s.set('browse.feeds', 'tabs');
    expect(browseTabs(), [Navigation.sourcesTab, 0, 1]);
    s.set('browse.sources', 'last');
    expect(browseTabs(), [0, 1, Navigation.sourcesTab]);
    nav.homeTab.value = Navigation.sourcesTab;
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
    ('desktop', Size(900, 860), 'auto'),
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
      expect(listed('Alpha newest'), findsOneWidget);
      expect(listed('Zeta newest'), findsOneWidget);
      expect(app.settings.recent.map((r) => (r.source, r.query.text)), [(allSources, 'cats')]);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets("turning off Browse's search bar in Settings takes it off Browse", (t) async {
    await start(t, layout: 'touch', size: const Size(390, 844), style: 'material');
    app.sources['a'] = FeedSource('a', 'Alpha');
    app.sources['z'] = FeedSource('z', 'Zeta');
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    nav.go('home');
    await t.pumpAndSettle();
    expect(find.byType(SearchLauncher), findsOneWidget);
    nav.go('settings');
    await t.pumpAndSettle();
    app.settings.set('nav.search', false);
    await t.pumpAndSettle();
    nav.go('home');
    await t.pumpAndSettle();
    expect(find.byType(SearchLauncher), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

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
      expect(listed('Zeta popular'), findsOneWidget);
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
      expect(listed('Alpha newest'), findsOneWidget, reason: 'the others carry on');
      await t.tap(find.text('Open the check'));
      await t.pumpAndSettle();
      expect(listed('Checked newest'), findsOneWidget);

      c.passed = false;
      await t.pumpWidget(MaterialApp(home: Scaffold(body: feedFor(FeedTab('', 'c', SearchQuery())))));
      await t.pumpAndSettle();
      expect(find.text('Open the check'), findsOneWidget);
      await t.tap(find.text('Open the check'));
      await t.pumpAndSettle();
      expect(listed('Checked newest'), findsOneWidget);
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
