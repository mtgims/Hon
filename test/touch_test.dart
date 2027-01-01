import 'dart:async';
import 'dart:io';
import 'dart:math' as math show pow;
import 'dart:math' show max;
import 'dart:ui' show PointerDeviceKind, SemanticsAction, Tristate;

import 'package:extension_engine/extension_engine.dart' show SiteWait;
import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/local_pages.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/background.dart';
import 'package:hon/core/blacklist.dart';
import 'package:hon/core/downloads.dart';
import 'package:hon/core/l10n.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/net.dart';
import 'package:hon/core/reading.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/main.dart';
import 'package:hon/sources/source.dart';
import 'package:hon/ui/history_screen.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:hon/ui/chapters.dart';
import 'package:hon/ui/detail_screen.dart';
import 'package:hon/ui/feed.dart';
import 'package:hon/ui/gallery_card.dart';
import 'package:hon/ui/downloads_screen.dart';
import 'package:hon/ui/reader_screen.dart';
import 'package:hon/ui/search_screen.dart';
import 'package:hon/ui/settings_screen.dart';
import 'package:hon/ui/shell.dart';
import 'package:hon/ui/widgets.dart';
import 'package:material_ui/material_ui.dart';
import 'package:hon/core/work.dart';
import 'package:hon/ui/navigation.dart';
import 'support/fonts.dart';

Future<void> start(WidgetTester t, {Size size = const Size(375, 834)}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.runAsync(() async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.existsSync() ? d.deleteSync(recursive: true) : null);
    app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
  });
  app.settings
    ..set('ui.layout', 'touch')
    ..set('theme.motion', 'off');
  app.settings.tabs = [];
}

class PillSource extends Source {
  @override
  String get id => 'pills';
  @override
  String get name => 'A source with a long name';
  @override
  Map<String, String> get feeds => const {'': 'Everything', 'popular': 'Popular this week'};
  @override
  Map<String, String> get sorts => const {'': 'Newest first', 'top': 'Highest rated'};
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class ChapterSource extends Source {
  @override
  String get id => 'ch';
  @override
  String get name => 'Chapters';
  @override
  bool get signedIn => false;
  @override
  bool get hasFavorites => false;
  static final series = Gallery(source: 'ch', id: 's', title: 'A long running series', kind: 'series', tags: [Tag.parse('tag:action')], chapters: [
    for (var i = 1; i <= 3; i++) Chapter(id: 'c$i', title: i == 2 ? 'The middle one' : '', number: i.toDouble(), pages: 4, posted: DateTime.utc(2026, i)),
  ]);
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async => g.chapter.isEmpty ? series : series.chapterOf(series.chapters.firstWhere((c) => c.id == g.chapter));
  @override
  Future<ResultPage> search(SearchQuery q, {String? cursor, Stop? stop}) async => ResultPage([]);
  @override
  Future<ResultPage> favorites({String? cursor, String query = '', String folder = '', Stop? stop}) async => ResultPage([]);
  @override
  Future<Uri> pageUrl(Gallery g, int index, {int attempt = 0, bool original = false}) async => Uri.parse('http://127.0.0.1:9/$index');
  @override
  Uri webUrl(Gallery g) => Uri.parse('http://127.0.0.1:9/');
  @override
  Gallery? parseLink(String text) => null;
}

class SignedPills extends ChapterSource {
  @override
  String get id => 'pills';
  @override
  bool get signedIn => true;
  @override
  bool get hasFavorites => true;
  @override
  Future<ResultPage> favorites({String? cursor, String query = '', String folder = '', Stop? stop}) async => ResultPage([g(1), g(2)]);
}

class NamedSource extends ChapterSource {
  @override
  final String id, name;
  NamedSource(this.id, this.name);
}

class _AsksToWait extends SlowSource {
  final DateTime until;
  _AsksToWait(this.until);
  @override
  DateTime? get asksToWaitUntil => until;
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async => throw SourceException('Slow down', code: 'limit');
}

class _LongWait implements SiteGate {
  final DateTime until;
  var asked = 0;
  _LongWait(this.until);
  @override
  Future<void> slot(String source, Uri u, {bool later = false, bool Function()? wanted}) async {
    asked++;
    throw SiteWait(u.host, until);
  }

  @override
  void retryAfter(String source, String host, Duration wait) {}
}

class SlowSource extends ChapterSource {
  Duration wait = Duration.zero;
  @override
  String get id => 'slow';
  @override
  String get name => 'Slow site';
  @override
  Duration get waiting => wait;
  @override
  Future<Uri> pageUrl(Gallery g, int i, {int attempt = 0, bool original = false}) async => Uri.parse('https://img.test/$i.png');
}

class LongSource extends ChapterSource {
  final Gallery series;
  LongSource(this.series);
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async => g.chapter.isEmpty ? series : series.chapterOf(series.chapters.firstWhere((c) => c.id == g.chapter));
}

/// The series page's Read button, whole on one line or split over two.
Finder readLabel(String s) => find.byWidgetPredicate((w) => w is ReadLabel && w.text.contains(s));

Gallery g(int i) => Gallery(source: 'none', id: '$i', title: 'Gallery $i', pages: 9, tags: [Tag.parse('tag:glasses')]);

/// Six pages that have come.
Widget reader() {
  final files = [for (var i = 0; i < 6; i++) File('/nonexistent/$i.png')];
  for (final f in files) {
    fileSizes[FileImage(f)] = const Size(1000, 1400);
  }
  return MaterialApp(home: ReaderScreen(Gallery(source: 'none', id: '1', title: 'Reading', pages: 6), pages: [for (final f in files) FilePage(f)]));
}

Future<void> pinch(WidgetTester t, Offset mid, double from, double to) async {
  final a = await t.startGesture(mid - Offset(from / 2, 0), pointer: 7);
  final b = await t.startGesture(mid + Offset(from / 2, 0), pointer: 8);
  await t.pump();
  for (var i = 1; i <= 10; i++) {
    final w = from + (to - from) * i / 10;
    await a.moveTo(mid - Offset(w / 2, 0));
    await b.moveTo(mid + Offset(w / 2, 0));
    await t.pump();
  }
  await a.up();
  await b.up();
  await t.pump();
}

/// Page spinners never settle.
Future<void> settle(WidgetTester t) async {
  for (var i = 0; i < 30; i++) {
    await t.pump(const Duration(milliseconds: 40));
  }
}

/// Opens the rest of a settings page, and goes back to its top.
Future<void> moreOptions(WidgetTester t) async {
  final row = find.text('More options');
  await t.ensureVisible(row);
  await t.pumpAndSettle();
  await t.tap(row);
  await t.pumpAndSettle();
  Scrollable.of(t.element(row)).position.jumpTo(0);
  await t.pumpAndSettle();
}

void main() {
  for (final (name, settings, size) in const <(String, Map<String, Object>, Size)>[
    ('phone', {}, Size(375, 834)),
    ('phone, iOS', {'ui.style': 'ios'}, Size(375, 834)),
    ('tabs on top', {'nav.style': 'top'}, Size(1180, 820)),
    ('tablet sidebar', {'nav.style': 'sidebar'}, Size(1180, 820)),
    ('rail', {'nav.style': 'rail'}, Size(1180, 820)),
    ('computer', {'ui.layout': 'desktop'}, Size(1400, 860)),
  ]) {
    testWidgets('a screen reader finds the sections and the page ($name)', (t) async {
      final handle = t.ensureSemantics();
      await start(t, size: size);
      settings.forEach(app.settings.set);
      await t.pumpWidget(const ReaderApp());
      await t.pumpAndSettle();
      bool has(String s) => find.semantics.byPredicate((n) => [n.label, n.tooltip].any((x) => x.split('\n').contains(s))).evaluate().isNotEmpty;
      expect([has('Library'), has('Updates')], [true, true]);
      expect(has('Import a full backup…'), isTrue, reason: 'the page beside them');
      handle.dispose();
    });
  }

  for (final (style, size) in const [('ios', Size(375, 834)), ('android', Size(1180, 820))]) {
    testWidgets('a section’s menu opens by a hold, a right-click and a screen reader ($style, ${size.width})', (t) async {
      final handle = t.ensureSemantics();
      await start(t, size: size);
      app.settings.set('ui.style', style);
      await t.pumpWidget(const ReaderApp());
      await t.pumpAndSettle();
      final library = find.byWidgetPredicate((w) => w is Semantics && w.properties.button == true && w.properties.label == 'Library');
      Future<void> shows(String how, Future<void> Function() open) async {
        await open();
        await t.pumpAndSettle();
        expect(find.text('Customize navigation…'), findsOneWidget, reason: how);
        Navigator.of(t.element(find.text('Customize navigation…'))).pop();
        await t.pumpAndSettle();
      }

      await shows('hold', () => t.longPress(library));
      await shows('right-click', () => t.tap(library, buttons: kSecondaryButton, kind: PointerDeviceKind.mouse));
      await shows('screen reader', () async => t.semantics.longPress(find.semantics.byPredicate((n) => n.label == 'Library' && n.getSemanticsData().hasAction(SemanticsAction.longPress))));
      handle.dispose();
    });
  }

  testWidgets('App size scales everything and taps still land', (t) async {
    await start(t, size: const Size(400, 800));
    app.settings.set('theme.uiScale', 1.25);
    await t.pumpWidget(const ReaderApp());
    await settle(t);
    final inner = MediaQuery.of(t.element(find.byType(Shell)));
    expect(inner.size, const Size(320, 640));
    expect(inner.devicePixelRatio, 1.25);
    // The bar's "History" is drawn 1.25 times as big as it lays out, and a tap on it lands.
    final label = find.text('History').last;
    final drawn = t.getBottomRight(label) - t.getTopLeft(label);
    expect(drawn.dx / t.getSize(label).width, closeTo(1.25, .01));
    await t.tap(label);
    await settle(t);
    expect(nav.current, 'history');
    expect(t.takeException(), isNull);

    app.settings.set('theme.uiScale', 1.0);
    await settle(t);
    expect(MediaQuery.of(t.element(find.byType(Shell))).size, const Size(400, 800));
  });

  testWidgets('the reader opens over sections that each have a floating button', (t) async {
    await start(t);
    app.settings.nav = ['library', 'blacklist', 'favorites', 'settings'];
    app.sources['pills'] = SignedPills();
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    for (final s in ['blacklist', 'favorites', 'library']) {
      nav.go(s);
      await settle(t);
    }
    expect(find.byType(FloatingActionButton, skipOffstage: false), findsNWidgets(2));
    t.state<NavigatorState>(find.byType(Navigator).first).push(MaterialPageRoute<void>(builder: (_) => ReaderScreen(g(1), pages: [for (var i = 0; i < 3; i++) FilePage(File('/nonexistent/$i.png'))])));
    await settle(t);
    expect(t.takeException(), isNull);
    expect(find.byType(ReaderScreen), findsOneWidget);
  });

  testWidgets('the first start asks for a language, and the pick shows at once', (t) async {
    await start(t);
    app.persist = true; // the question is only skipped for tests
    addTearDown(() => setLanguage('en'));
    app.settings.nav = ['library', 'history', 'settings'];
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    expect(find.text('Español (España)'), findsOneWidget);
    await t.tap(find.text('Español (España)'));
    await t.pumpAndSettle();
    expect(find.text('Continuar'), findsOneWidget);
    await t.tap(find.text('Continuar'));
    await t.pumpAndSettle();
    expect(app.settings.s('ui.language'), 'es-ES');
    expect(app.settings.languageAsked, isTrue);
    expect(find.text('Contenido para adultos'), findsOneWidget);
    FilledButton go() => t.widget(find.widgetWithText(FilledButton, 'Continuar'));
    expect(go().onPressed, isNull, reason: 'neither answer is picked beforehand');
    expect(find.byType(Shell), findsNothing, reason: "nothing behind the questions isn't set up yet");
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('Idioma'), findsOneWidget, reason: 'back goes to the question before');
    expect(app.settings.adultAsked, isFalse);
    await t.tap(find.text('Continuar'));
    await t.pumpAndSettle();
    await t.tap(find.text('Ocultar'));
    await t.pumpAndSettle();
    await t.tap(find.text('Continuar'));
    await t.pumpAndSettle();
    expect(app.settings.s('bl.adult'), 'hide');
    expect(find.text('Biblioteca'), findsWidgets);
    expect(find.text('Ajustes'), findsWidgets);

    await t.pumpWidget(const SizedBox());
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    expect(find.text('Español (España)'), findsNothing);
    expect(find.text('Contenido para adultos'), findsNothing);
    app.persist = false;
  });

  testWidgets('an update never asks about adult content, and keeps showing it', (t) async {
    await start(t);
    app.persist = true;
    app.settings
      ..languageAsked = true
      ..set('about.seen', '1.4.1')
      ..set('about.whatsNew', false);
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    expect(find.text('Adult content'), findsNothing);
    expect(app.settings.s('bl.adult'), 'show');
    app.persist = false;
  });

  testWidgets('Settings opens on its list when entered from another section', (t) async {
    await start(t);
    app.settings.nav = ['library', 'history', 'settings'];
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    final bar = find.byType(NavigationBar);
    Future<void> tab(String name) async {
      nav.showBars(); // scrolling the list folded it
      await t.pumpAndSettle();
      await t.tap(find.descendant(of: bar, matching: find.text(name)).hitTestable());
      await t.pumpAndSettle();
    }

    double offset() => t
        .state<ScrollableState>(find.descendant(of: find.byType(SingleChildScrollView), matching: find.byType(Scrollable)).first)
        .position
        .pixels;

    await tab('Settings');
    await t.tap(find.text('Appearance'));
    await t.pumpAndSettle();
    expect(nav.settingsCategory.value, 'Appearance');
    await tab('Library');
    await tab('Settings');
    expect(nav.settingsCategory.value, isNull);
    expect(find.text('Search settings'), findsOneWidget);

    await t.drag(find.byType(SettingsScreen), const Offset(0, -300));
    await t.pumpAndSettle();
    final scrolled = offset();
    expect(scrolled, greaterThan(0));
    // Back from a page keeps the list's place.
    await t.tap(find.descendant(of: find.byType(SettingsTile), matching: find.byType(ListTile)).hitTestable().first);
    await t.pumpAndSettle();
    expect(nav.settingsCategory.value, isNotNull);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect((nav.settingsCategory.value, offset()), (null, scrolled));

    await tab('Library');
    await tab('Settings');
    expect(offset(), 0);

    // A link into a page still lands on it.
    await tab('Library');
    openSettings('Reader');
    await t.pumpAndSettle();
    expect((nav.current, nav.settingsCategory.value), ('settings', 'Reader'));
  });

  testWidgets('back: page, section, first section, then out', (t) async {
    await start(t);
    app.settings.nav = ['library', 'history', 'blacklist', 'settings'];
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    Future<bool> back() async {
      final r = await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      return r;
    }

    nav.go('history');
    await t.pump();
    nav.go('settings');
    openSettings('Reader');
    await t.pumpAndSettle();
    expect(await back(), isTrue);
    expect((nav.current, nav.settingsCategory.value), ('settings', null));
    expect(await back(), isTrue);
    expect(nav.current, 'library');
    final calls = <String>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (c) async {
      calls.add(c.method);
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await back();
    expect(calls, contains('SystemNavigator.pop'));

    app.settings.set('nav.back', 'previous');
    nav.go('history');
    nav.go('settings');
    await t.pumpAndSettle();
    await back();
    expect(nav.current, 'history');

    // A gallery opened inside a section closes before the section does.
    nav.keys['history']!.currentState!.push(MaterialPageRoute<void>(builder: (_) => DetailScreen(g(1))));
    await t.pumpAndSettle();
    await back();
    expect(find.byType(DetailScreen), findsNothing);
    expect(nav.current, 'history');

    calls.clear();
    app.settings.set('nav.back', 'exit');
    await t.pumpAndSettle();
    await back();
    expect(calls, contains('SystemNavigator.pop'));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets("back from a chapter's reader returns to the series' page in Search", (t) async {
    await start(t);
    app.sources['ch'] = ChapterSource();
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    app.settings.nav = [...app.settings.nav, 'search']; // not in the default bar
    await t.pump();
    nav.go('search');
    await t.pumpAndSettle();
    nav.keys['search']!.currentState!.push(MaterialPageRoute<void>(builder: (_) => DetailScreen(ChapterSource.series)));
    await settle(t);
    await t.scrollUntilVisible(find.text('Chapter 1'), 200, scrollable: find.byType(Scrollable).last);
    await t.tap(find.text('Chapter 1'));
    await settle(t);
    expect(find.byType(ReaderScreen), findsOneWidget);
    // Turned sideways and back while reading.
    t.view.physicalSize = const Size(834, 375);
    await settle(t);
    t.view.physicalSize = const Size(375, 834);
    await settle(t);
    // Android's predictive back: start, then commit.
    Future<void> gesture(String method, [Object? args]) => t.binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/backgesture', const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)), (_) {});
    await gesture('startBackGesture', {'touchOffset': [10.0, 400.0], 'progress': 0.0, 'swipeEdge': 0});
    await t.pump();
    await gesture('commitBackGesture');
    await settle(t);
    expect(find.byType(ReaderScreen), findsNothing);
    expect(find.byType(DetailScreen), findsOneWidget, reason: "the series' page is still there");
    expect(nav.current, 'search');

    // Read straight from a card: the series' page opens under the reader.
    nav.keys['search']!.currentState!.pop();
    await settle(t);
    expect(find.byType(DetailScreen), findsNothing);
    unawaited(continueSeries(nav.keys['search']!.currentContext!, ChapterSource.series));
    await settle(t);
    expect(find.byType(ReaderScreen), findsOneWidget);
    await t.binding.handlePopRoute();
    await settle(t);
    expect(find.byType(ReaderScreen), findsNothing);
    expect(find.byType(DetailScreen), findsOneWidget, reason: 'Back leads to the chapters');
    await t.binding.handlePopRoute();
    await settle(t);
    expect(find.byType(DetailScreen), findsNothing);
    expect(nav.current, 'search');
    await t.pumpWidget(const SizedBox());
  });

  // Read on a series' page opened a second copy of the page, so Back from the reader needed two
  // presses to leave the series.
  testWidgets("Read on a series' page opens the reader over that page, not over a copy of it", (t) async {
    await start(t);
    app.sources['ch'] = ChapterSource();
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    nav.go('home');
    await settle(t);
    nav.keys['home']!.currentState!.push(MaterialPageRoute<void>(builder: (_) => DetailScreen(ChapterSource.series)));
    await settle(t);
    await t.tap(find.byType(ReadLabel).first);
    await settle(t);
    expect(find.byType(ReaderScreen), findsOneWidget);
    await t.binding.handlePopRoute();
    await settle(t);
    expect(find.byType(ReaderScreen), findsNothing);
    expect(find.byType(DetailScreen), findsOneWidget);
    await t.binding.handlePopRoute();
    await settle(t);
    expect(find.byType(DetailScreen), findsNothing, reason: 'one Back leaves the series');
    await t.pumpWidget(const SizedBox());
  });

  // Android's back swipe went to every navigator's top page, so the series' page under the reader
  // went back with it and you landed in the library.
  testWidgets("back swipe from a chapter's reader opened in the library returns to the series' page", (t) async {
    await start(t);
    app.settings.set('theme.motion', 'on'); // predictive back needs the page transitions
    app.sources['ch'] = ChapterSource();
    app.shelf.add(ChapterSource.series);
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    // A page left open in Browse, a hidden section, keeps its place too.
    nav.go('home');
    await settle(t);
    nav.keys['home']!.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Text('left open in Browse')));
    await settle(t);
    nav.go('library');
    await settle(t);
    await t.tap(find.byType(GalleryCard).first);
    await settle(t);
    expect(find.byType(DetailScreen), findsOneWidget);
    await t.scrollUntilVisible(find.text('Chapter 1'), 200, scrollable: find.byType(Scrollable).last);
    await t.tap(find.text('Chapter 1'));
    await settle(t);
    expect(find.byType(ReaderScreen), findsOneWidget);
    Future<void> swipe() async {
      Future<void> gesture(String method, [Object? args]) => t.binding.defaultBinaryMessenger.handlePlatformMessage(
          'flutter/backgesture', const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)), (_) {});
      await gesture('startBackGesture', {'touchOffset': [10.0, 400.0], 'progress': 0.0, 'swipeEdge': 0});
      await t.pump();
      await gesture('commitBackGesture');
      await settle(t);
    }

    await swipe();
    expect(find.byType(ReaderScreen), findsNothing);
    expect(find.byType(DetailScreen), findsOneWidget, reason: "Back leads to the series' page");
    expect(nav.current, 'library');
    await swipe();
    expect(find.byType(DetailScreen), findsNothing);
    expect(nav.current, 'library');
    nav.go('home');
    await settle(t);
    expect(find.text('left open in Browse'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  for (final style in ['material', 'ios']) {
    testWidgets('$style: search filters are for the source picked; a tab picks its source from one menu', (t) async {
      await start(t);
      app.settings.set('ui.style', style);
      app.sources['ch'] = ChapterSource();
      for (final (i, n) in ['One site with a long name', 'Another long-named site', 'A third site'].indexed) {
        app.sources['s$i'] = NamedSource('s$i', n);
      }
      await t.pumpWidget(MaterialApp(home: Builder(builder: (c) => Scaffold(body: Column(children: [
            TextButton(onPressed: () => editQuery(c, FeedTab('', 'ch', SearchQuery())), child: const Text('filters')),
            TextButton(onPressed: () => editQuery(c, FeedTab('Tab', 'ch', SearchQuery()), withName: true), child: const Text('tab')),
          ])))));
      await t.tap(find.text('filters'));
      await settle(t);
      expect(t.takeException(), isNull);
      expect(find.text('Filters for Chapters'), findsOneWidget);
      expect(find.text('Source'), findsNothing, reason: 'Search already picked it');
      await t.tap(find.byTooltip('Close'));
      await settle(t);

      await t.tap(find.text('tab'));
      await settle(t);
      expect(t.takeException(), isNull);
      expect(find.text('Source'), findsOneWidget);
      expect(find.byType(SegmentedButton<String>), findsNothing);
      await t.tap(find.byTooltip('Source'));
      await settle(t);
      expect(find.text('Another long-named site'), findsOneWidget, reason: 'every source in the menu');
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('covers: long-press sheet, select several, back clears, pinch does nothing', (t) async {
    await start(t);
    await t.pumpWidget(MaterialApp(home: Scaffold(body: Feed((_, _) async => ResultPage([for (var i = 0; i < 12; i++) g(i)])))));
    await t.pumpAndSettle();
    await t.longPress(find.text('Gallery 0'));
    await t.pumpAndSettle();
    await t.tap(find.text('Select'));
    await t.pumpAndSettle();
    expect(find.text('1 selected'), findsOneWidget);
    await t.tap(find.text('Gallery 1'));
    await t.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);
    await t.longPress(find.text('Gallery 3'));
    await t.pumpAndSettle();
    expect(find.text('4 selected'), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.textContaining('selected'), findsNothing);

    app.settings.set('grid.longPress', 'select');
    await t.pump();
    await t.longPress(find.text('Gallery 0'));
    await t.pumpAndSettle();
    expect(find.text('1 selected'), findsOneWidget);
    await t.tap(find.byIcon(Icons.close));
    await t.pumpAndSettle();

    double width() => t.getSize(find.byType(GalleryCard).first).width;
    final two = width();
    await pinch(t, const Offset(180, 400), 260, 120); // no pinch to resize covers
    await t.pumpAndSettle();
    expect(width(), closeTo(two, 1));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('reader: sides turn pages at once, the middle shows the bars, and a double-tap zooms', (t) async {
    await start(t);
    app.settings.set('reader.pageNumber', true);
    await t.pumpWidget(reader());
    await t.pump();
    await t.tapAt(const Offset(350, 400));
    await t.pump();
    expect(find.text('2 / 6'), findsOneWidget);
    await t.tapAt(const Offset(350, 400)); // quick turns never zoom
    await t.pump();
    expect(find.text('3 / 6'), findsOneWidget);
    await t.tapAt(const Offset(20, 400));
    await t.pump();
    expect(find.text('2 / 6'), findsOneWidget);

    await t.pump(const Duration(seconds: 1));
    await t.tapAt(const Offset(187, 400));
    await t.pump(const Duration(milliseconds: 180));
    await t.pump();
    expect(find.text('Reading'), findsOneWidget);
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('Reading'), findsOneWidget);
    await t.tapAt(const Offset(187, 400));
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('Reading'), findsNothing);

    double scale() => t.widget<InteractiveViewer>(find.byType(InteractiveViewer).first).transformationController!.value.getMaxScaleOnAxis();
    await t.pump(const Duration(seconds: 1));
    await t.tapAt(const Offset(187, 400));
    await t.pump(const Duration(milliseconds: 80));
    await t.tapAt(const Offset(187, 400));
    await t.pump(const Duration(milliseconds: 400));
    expect(scale(), closeTo(2.5, .01));
    expect(find.text('Reading'), findsNothing);
    // Enlarged: a side tap opens the menu instead of turning the page.
    await t.tapAt(const Offset(350, 400));
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('Reading'), findsOneWidget);
    expect(find.text('2 / 6'), findsNothing); // bars replace the number
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('reader: two fingers zoom the page and never turn it', (t) async {
    await start(t);
    app.settings.set('reader.pageNumber', true);
    await t.pumpWidget(reader());
    await t.pump();
    await pinch(t, const Offset(187, 400), 80, 300);
    await settle(t);
    final c = t.widget<InteractiveViewer>(find.byType(InteractiveViewer).first).transformationController!;
    expect(c.value.getMaxScaleOnAxis(), greaterThan(1.5));
    expect(find.text('1 / 6'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('reader: a pinch with one finger still, as hands do it, zooms the page', (t) async {
    await start(t);
    app.settings.set('reader.pageNumber', true);
    await t.pumpWidget(reader());
    await t.pump();
    // Thumb stays; the index finger lands a moment later and moves out, sideways and up.
    final thumb = await t.startGesture(const Offset(150, 450), pointer: 7);
    await t.pump(const Duration(milliseconds: 40));
    final index = await t.startGesture(const Offset(200, 400), pointer: 8);
    await t.pump(const Duration(milliseconds: 16));
    for (var i = 1; i <= 12; i++) {
      await index.moveTo(Offset(200 + 12.0 * i, 400 - 6.0 * i));
      await t.pump(const Duration(milliseconds: 16));
    }
    await index.up();
    await thumb.up();
    await settle(t);
    final c = t.widget<InteractiveViewer>(find.byType(InteractiveViewer).first).transformationController!;
    expect(c.value.getMaxScaleOnAxis(), greaterThan(1.5));
    expect(find.text('1 / 6'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  for (final fit in ['width', 'height', 'none']) {
    testWidgets('reader: pages zoom with every page fit ($fit)', (t) async {
      await start(t);
      app.settings
        ..set('reader.pageNumber', true)
        ..set('reader.fit', fit);
      await t.pumpWidget(reader());
      await t.pump();
      await pinch(t, const Offset(187, 400), 80, 300);
      await settle(t);
      final c = t.widget<InteractiveViewer>(find.byType(InteractiveViewer).first).transformationController!;
      expect(c.value.getMaxScaleOnAxis(), greaterThan(1.5));
      expect(find.text('1 / 6'), findsOneWidget);
      // Double-tap in the middle zooms too, and again goes back.
      await t.pump(const Duration(seconds: 1));
      await t.tapAt(const Offset(187, 400));
      await t.pump(const Duration(milliseconds: 80));
      await t.tapAt(const Offset(187, 400));
      await t.pump(const Duration(milliseconds: 400));
      expect(c.value.getMaxScaleOnAxis(), closeTo(1, .01));
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('continuous: a pinch with one finger still, as hands do it, zooms', (t) async {
    await start(t);
    app.settings.set('reader.mode', 'webtoon');
    await t.pumpWidget(reader());
    await t.pump();
    double width() => t.getSize(find.byType(ListView)).width;
    final before = width();
    final thumb = await t.startGesture(const Offset(150, 450), pointer: 7);
    await t.pump(const Duration(milliseconds: 16));
    await thumb.moveBy(const Offset(0, -40)); // already scrolling
    await t.pump(const Duration(milliseconds: 40));
    final index = await t.startGesture(const Offset(200, 400), pointer: 8);
    await t.pump(const Duration(milliseconds: 16));
    for (var i = 1; i <= 12; i++) {
      await index.moveTo(Offset(200 + 12.0 * i, 400 - 6.0 * i));
      await t.pump(const Duration(milliseconds: 16));
    }
    await index.up();
    await thumb.up();
    await settle(t);
    expect(width(), greaterThan(before * 1.5));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('continuous: pinching in makes the strip narrower than the screen, centred, and the next chapter opens as narrow', (t) async {
    await start(t);
    app.settings.set('reader.mode', 'webtoon');
    Widget open(String chapter) => MaterialApp(
        home: ReaderScreen(Gallery(source: 'none', id: 'narrow', title: 'Narrow', chapter: chapter, pages: 6),
            pages: [for (var i = 0; i < 6; i++) FilePage(File('/nonexistent/$i.png'))]));
    // Whichever page is on screen: zoomed in, the first may have scrolled away.
    Rect pageRect() => t.getRect(find.byWidgetPredicate((w) => w.key is ValueKey<String> && (w.key! as ValueKey<String>).value.endsWith('-0')).first);
    await t.pumpWidget(open('c1'));
    await t.pump();
    expect(pageRect().width, closeTo(375, 1));
    await pinch(t, const Offset(187, 417), 240, 120);
    await settle(t);
    final r = pageRect();
    expect(r.width, closeTo(375 / 2, 12));
    expect(r.center.dx, closeTo(187.5, 1));
    expect(t.takeException(), isNull);

    await t.pumpWidget(const SizedBox());
    await t.pumpWidget(open('c2'));
    await t.pump();
    expect(pageRect().width, closeTo(r.width, 1));

    Future<void> doubleTap() async {
      await t.tapAt(const Offset(187, 417));
      await t.pump(const Duration(milliseconds: 80));
      await t.tapAt(const Offset(187, 417));
      await settle(t);
      await t.pump(const Duration(seconds: 1));
    }

    // Zoomed out, a double-tap goes to the screen's width; only from there does it zoom in.
    await doubleTap();
    expect(pageRect().width, closeTo(375, 1));
    await doubleTap();
    expect(pageRect().width, closeTo(375 * 2.5, 1));
    await doubleTap();
    expect(pageRect().width, closeTo(375, 1));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('continuous on desktop: Ctrl + wheel zooms out and in without scrolling', (t) async {
    await start(t, size: const Size(1600, 900));
    app.settings
      ..set('ui.layout', 'desktop')
      ..set('reader.mode', 'webtoon');
    await t.pumpWidget(MaterialApp(
        home: ReaderScreen(Gallery(source: 'none', id: 'wheel', title: 'Wheel', pages: 6),
            pages: [for (var i = 0; i < 6; i++) FilePage(File('/nonexistent/$i.png'))])));
    await t.pump();
    double width() => t.getSize(find.byKey(const ValueKey('none:wheel#0-0'))).width;
    ScrollPosition pos() => t.state<ScrollableState>(find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable))).position;
    expect(width(), closeTo(1600, 1));
    final mouse = TestPointer(1, PointerDeviceKind.mouse);
    await t.sendEventToBinding(mouse.hover(const Offset(800, 450)));
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.pump();
    for (var i = 0; i < 8; i++) {
      await t.sendEventToBinding(mouse.scroll(const Offset(0, 100)));
      await t.pump();
    }
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(t);
    expect(width(), closeTo(1600 / math.pow(1.1, 8), 4));
    expect(pos().pixels, 0);
    expect(t.getCenter(find.byKey(const ValueKey('none:wheel#0-0'))).dx, closeTo(800, 1));
    // Without Ctrl the wheel scrolls.
    await t.sendEventToBinding(mouse.scroll(const Offset(0, 100)));
    await settle(t);
    expect(pos().pixels, greaterThan(0));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Ctrl + =, Ctrl + - and Ctrl + 0 zoom the page, in pages and in continuous scroll', (t) async {
    await start(t, size: const Size(1600, 900));
    app.settings
      ..set('ui.layout', 'desktop')
      ..set('reader.mode', 'ltr');
    Future<void> keys(LogicalKeyboardKey k, [int times = 1]) async {
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      for (var i = 0; i < times; i++) {
        await t.sendKeyEvent(k);
      }
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle(t);
    }

    await t.pumpWidget(MaterialApp(
        home: ReaderScreen(Gallery(source: 'none', id: 'keys', title: 'Keys', pages: 6),
            pages: [for (var i = 0; i < 6; i++) FilePage(File('/nonexistent/$i.png'))])));
    await settle(t);
    double scale() => t.widget<InteractiveViewer>(find.byType(InteractiveViewer).hitTestable().first).transformationController!.value.getMaxScaleOnAxis();
    await keys(LogicalKeyboardKey.equal, 2);
    expect(scale(), closeTo(1.5625, .01));
    await keys(LogicalKeyboardKey.minus);
    expect(scale(), closeTo(1.25, .01));
    await keys(LogicalKeyboardKey.digit0);
    expect(scale(), closeTo(1, .01));

    app.settings.set('reader.mode', 'webtoon');
    await settle(t);
    double width() => t.getSize(find.byKey(const ValueKey('none:keys#0-0'))).width;
    await keys(LogicalKeyboardKey.minus, 3);
    expect(width(), closeTo(1600 / math.pow(1.25, 3), 4));
    await keys(LogicalKeyboardKey.digit0);
    expect(width(), closeTo(1600, 1));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('continuous: pinch keeps the place, double-tap resets, mode change keeps the page', (t) async {
    await start(t);
    app.settings
      ..set('reader.mode', 'webtoon')
      ..set('reader.pageNumber', true);
    await t.pumpWidget(reader());
    await t.pump();
    await t.drag(find.byType(ListView), const Offset(0, -1500));
    await settle(t);
    ScrollPosition now() => t.state<ScrollableState>(find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable))).position;
    var pos = now();
    final at = pos.pixels, total = pos.maxScrollExtent + 834;
    final number = t.widget<Text>(find.textContaining(' / 6')).data;
    await pinch(t, const Offset(187, 417), 100, 200);
    await settle(t);
    pos = now();
    final k = (pos.maxScrollExtent + 834) / total;
    expect(k, closeTo(2, .1));
    expect((pos.pixels + 417) / k, closeTo(at + 417, 3)); // same spot under the fingers
    expect(t.widget<Text>(find.textContaining(' / 6')).data, number);
    expect(t.takeException(), isNull);

    await t.pump(const Duration(seconds: 1));
    await t.tapAt(const Offset(187, 417));
    await t.pump(const Duration(milliseconds: 80));
    await t.tapAt(const Offset(187, 417));
    await settle(t);
    pos = now();
    expect(pos.maxScrollExtent + 834, closeTo(total, 1));
    expect(pos.pixels, closeTo(at, 4));

    // From the settings sheet, not through the reader's own menu.
    app.settings.set('reader.mode', 'ltr');
    await settle(t);
    expect(t.widget<Text>(find.textContaining(' / 6')).data, number);
    app.settings.set('reader.mode', 'webtoon');
    await settle(t);
    expect(t.widget<Text>(find.textContaining(' / 6')).data, number);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('leaving the reader brings the system bars back before the page under it shows', (t) async {
    await start(t);
    app.settings.set('theme.motion', 'on'); // predictive back and the closing slide
    app.settings.set('theme.predictiveBack', true);
    // A gesture-navigation phone.
    t.view.padding = const FakeViewPadding(top: 40, bottom: 48);
    t.view.viewPadding = const FakeViewPadding(top: 40, bottom: 48);
    final modes = <String>[];
    final m = t.binding.defaultBinaryMessenger;
    m.setMockMethodCallHandler(SystemChannels.platform, (c) async {
      if (c.method == 'SystemChrome.setEnabledSystemUIMode') modes.add('${c.arguments}'.split('.').last);
      return null;
    });
    addTearDown(() => m.setMockMethodCallHandler(SystemChannels.platform, null));
    app.settings.nav = ['library', 'history', 'settings'];
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    final pages = [for (var i = 0; i < 6; i++) FilePage(File('/nonexistent/$i.png'))];
    Future<void> read(String id, {bool replace = false}) => openLoading(nav.keys['library']!.currentContext!, 'Reading',
        () async => ReaderScreen(Gallery(source: 'none', id: id, title: 'Reading', pages: 6), pages: pages), replace: replace);
    Future<void> settle() async {
      for (var i = 0; i < 12; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
    }

    unawaited(read('1'));
    await settle();
    expect(modes.last, 'immersiveSticky');

    // Android's predictive back: the bars come back as the gesture starts, and go again if it's let go.
    Future<void> gesture(String method, [Object? args]) => m.handlePlatformMessage(
        'flutter/backgesture', const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)), (_) {});
    await gesture('startBackGesture', {'touchOffset': [10.0, 400.0], 'progress': 0.0, 'swipeEdge': 0});
    await t.pump();
    expect(modes.last, 'edgeToEdge');
    await gesture('cancelBackGesture');
    await settle();
    expect(find.byType(ReaderScreen), findsOneWidget);
    expect(modes.last, 'immersiveSticky');

    // Back: the bars are back while the reader is still sliding away.
    modes.clear();
    unawaited(t.binding.handlePopRoute());
    await t.pump();
    await t.pump(const Duration(milliseconds: 16));
    expect(find.byType(ReaderScreen), findsOneWidget);
    expect(modes, ['edgeToEdge']);
    await settle();
    expect(find.byType(ReaderScreen), findsNothing);
    expect(modes, ['edgeToEdge']);

    // The next chapter's reader keeps the bars hidden when the last one goes.
    unawaited(read('1'));
    await settle();
    unawaited(read('2', replace: true));
    await settle();
    expect(find.byType(ReaderScreen), findsOneWidget);
    expect(modes.last, 'immersiveSticky');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('reader: quick taps on the edge turn a page each, even mid-slide', (t) async {
    await start(t);
    app.settings
      ..set('theme.motion', 'on')
      ..set('reader.pageNumber', true);
    await t.pumpWidget(MaterialApp(
        home: ReaderScreen(Gallery(source: 'none', id: '1', title: 'Reading', pages: 30),
            pages: [for (var i = 0; i < 30; i++) FilePage(File('/nonexistent/$i.png'))])));
    await t.pump(const Duration(milliseconds: 500));
    for (var i = 0; i < 15; i++) {
      final f = await t.startGesture(const Offset(350, 500));
      await t.pump(const Duration(milliseconds: 50));
      await f.up();
      await t.pump(const Duration(milliseconds: 120));
    }
    await t.pump(const Duration(seconds: 1));
    expect(find.text('16 / 30'), findsOneWidget);
    // And back the same way.
    for (var i = 0; i < 5; i++) {
      final f = await t.startGesture(const Offset(20, 500));
      await t.pump(const Duration(milliseconds: 50));
      await f.up();
      await t.pump(const Duration(milliseconds: 120));
    }
    await t.pump(const Duration(seconds: 1));
    expect(find.text('11 / 30'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('reader: volume buttons only when asked, slider jumps on release, sleep and rotation', (t) async {
    await start(t);
    final window = <String>[], platform = <String>[];
    final m = t.binding.defaultBinaryMessenger;
    m.setMockMethodCallHandler(const MethodChannel('hon/window'), (c) async {
      if (c.method == 'keepAwake') window.add('${c.method} ${c.arguments}');
      return null;
    });
    m.setMockMethodCallHandler(SystemChannels.platform, (c) async {
      platform.add('${c.method} ${c.arguments}');
      return null;
    });
    addTearDown(() {
      m.setMockMethodCallHandler(const MethodChannel('hon/window'), null);
      m.setMockMethodCallHandler(SystemChannels.platform, null);
    });
    await t.pumpWidget(reader());
    await t.pump();
    expect(window, ['keepAwake true']);
    expect(await t.sendKeyEvent(LogicalKeyboardKey.audioVolumeDown), isFalse);
    app.settings.set('reader.volumeKeys', 'down');
    await t.pump();
    expect(await t.sendKeyEvent(LogicalKeyboardKey.audioVolumeDown), isTrue);
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.audioVolumeDown);
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.audioVolumeUp);
    await t.pump();
    await t.tapAt(const Offset(187, 400));
    await t.pump(const Duration(milliseconds: 300));
    final s = find.byType(Slider);
    expect(t.widget<Slider>(s).value, 1);

    final drag = await t.startGesture(t.getCenter(s));
    await drag.moveTo(t.getTopRight(s) + const Offset(-4, 20));
    await t.pump();
    expect(t.widget<Slider>(s).value, 5);
    expect((await app.history.everything()).values.single.page, 1); // not yet
    await drag.up();
    await settle(t);
    expect(find.bySemanticsLabel('Page 6 of 6'), findsOneWidget);
    expect((await app.history.everything()).values.single.page, 1, reason: 'a look at the end is not the place');

    app.settings.set('reader.orientation', 'landscape');
    await t.pump();
    expect(platform.last, contains('landscapeLeft'));
    await t.pumpWidget(const SizedBox());
    expect(window.last, 'keepAwake false');
    expect(platform.where((c) => c.contains('setPreferredOrientations')).last, isNot(contains('landscape')));
  });

  testWidgets('history: remove one entry, undo puts it back', (t) async {
    await start(t);
    for (var i = 0; i < 3; i++) {
      app.history.record(g(i), i);
    }
    await t.pumpWidget(MaterialApp(home: Scaffold(body: const HistoryScreen())));
    await t.pumpAndSettle();
    await t.longPress(find.text('Gallery 1'));
    await t.pumpAndSettle();
    await t.tap(find.text('Remove from history'));
    await t.pumpAndSettle();
    expect(find.text('Gallery 1'), findsNothing);
    expect(find.text('Gallery 0'), findsOneWidget);
    expect(find.text('Gallery 2'), findsOneWidget);
    expect((await app.history.everything())[g(1).key]!.hidden, isTrue, reason: 'off the list, progress kept');
    await t.tap(find.text('Undo'));
    await t.pumpAndSettle();
    expect(find.text('Gallery 1'), findsOneWidget);
    expect((await app.history.everything())[g(1).key]?.page, 1);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('history: one card per series, at the chapter read last; removing it keeps what was read', (t) async {
    await start(t);
    final series = Gallery(source: 'none', id: 's', title: 'Long series', kind: 'series', chapters: [
      for (var n = 1; n <= 3; n++) Chapter(id: 'c$n', title: '', number: n.toDouble(), pages: 20),
    ]);
    for (final c in series.chapters) {
      app.history.record(series.chapterOf(c), 19);
    }
    app.history.record(series.chapterOf(series.chapters[1]), 4); // went back to chapter 2
    app.history.record(g(7), 3);
    await t.pumpWidget(MaterialApp(home: Scaffold(body: const HistoryScreen())));
    await t.pumpAndSettle();
    expect(find.textContaining('Long series'), findsOneWidget);
    expect(find.text('Gallery 7'), findsOneWidget);
    expect(find.textContaining('Chapter 2 · p. 5/20 · '), findsOneWidget);

    await t.longPress(find.textContaining('Long series'));
    await t.pumpAndSettle();
    expect(find.text('Continue Chapter 2'), findsOneWidget);
    await t.tap(find.text('Remove from history'));
    await t.pumpAndSettle();
    expect(find.textContaining('Long series'), findsNothing);
    expect(app.history.finished(series.chapterOf(series.chapters[2])), isTrue, reason: 'chapter 3 still read');
    expect((await app.history.everything())[series.chapterOf(series.chapters[1]).key]!.page, 4);

    app.history.record(series.chapterOf(series.chapters[2]), 2); // reading it again lists it again
    await t.pumpAndSettle();
    expect(find.textContaining('Chapter 3 · p. 3/20 · '), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('history: a long list is read a page at a time as it scrolls, and search finds past the first page', (t) async {
    await start(t);
    for (var i = 0; i < 120; i++) {
      app.history.record(g(i), 0);
    }
    await t.pumpWidget(MaterialApp(home: Scaffold(body: const HistoryScreen())));
    await t.pumpAndSettle();
    int listed() => (t.widget<ListView>(find.byType(ListView)).childrenDelegate as SliverChildBuilderDelegate).childCount!;
    expect(find.text('Gallery 119'), findsOneWidget, reason: 'newest first');
    expect(listed(), 1 + 50 + 1, reason: 'a heading, the first 50, and the end that reads more');
    for (var i = 0; i < 40 && find.text('Gallery 0').evaluate().isEmpty; i++) {
      await t.drag(find.byType(ListView), const Offset(0, -2000));
      await t.pumpAndSettle();
    }
    expect(find.text('Gallery 0'), findsOneWidget, reason: 'the oldest comes in at the end');
    expect(listed(), 1 + 120);

    await t.tap(find.byTooltip('Search history'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'gallery 3');
    await t.pumpAndSettle();
    expect(find.text('Gallery 3'), findsOneWidget, reason: 'older than the first page, found anyway');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('history: filters reach it once turned on there, past a page that is all hidden', (t) async {
    await start(t);
    app.history.record(Gallery(source: 'none', id: 'old', title: 'Old one', pages: 9), 0);
    for (var i = 0; i < 60; i++) {
      app.history.record(g(i), 0);
    }
    app.settings.rules = [BlRule(field: BlField.title, pattern: 'Gallery', match: BlMatch.contains)];
    await t.pumpWidget(MaterialApp(home: Scaffold(body: const HistoryScreen())));
    await t.pumpAndSettle();
    expect(find.text('Gallery 59'), findsOneWidget, reason: 'off by default');

    app.settings.set('bl.history', true);
    await t.pumpAndSettle();
    expect(find.textContaining('Gallery'), findsNothing);
    expect(find.text('Old one'), findsOneWidget);

    app.settings.rules = [...app.settings.rules, BlRule(field: BlField.title, pattern: 'Old one')];
    await t.pumpAndSettle();
    expect(find.text('Only titles your filters hide'), findsOneWidget);

    app.settings.rules = [BlRule(field: BlField.title, pattern: 'Old one', action: BlAction.dim)];
    await t.pumpAndSettle();
    await t.scrollUntilVisible(find.text('Old one'), 2000);
    expect(t.widget<Opacity>(find.ancestor(of: find.text('Old one'), matching: find.byType(Opacity)).first).opacity, .3);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('history: a list under day headings, with a remove button and search', (t) async {
    await start(t);
    for (var i = 0; i < 3; i++) {
      app.history.record(g(i), i);
    }
    (await app.history.everything())[g(0).key]!.at = DateTime.now().subtract(const Duration(days: 1));
    (await app.history.everything())[g(1).key]!.at = DateTime(2020, 3, 4, 10, 30);
    await t.pumpWidget(MaterialApp(home: Scaffold(body: const HistoryScreen())));
    await t.pumpAndSettle();
    expect(find.text('Today'), findsOneWidget);
    expect(find.text('Yesterday'), findsOneWidget);
    expect(find.textContaining('2020'), findsOneWidget);
    expect(t.getTopLeft(find.text('Today')).dy, lessThan(t.getTopLeft(find.text('Yesterday')).dy));
    expect(find.textContaining('p. 3/9 · '), findsOneWidget);

    await t.tap(find.byTooltip('Remove from history').first);
    await t.pumpAndSettle();
    expect(find.text('Gallery 2'), findsNothing);
    expect(find.text('Today'), findsNothing);
    await t.tap(find.text('Undo'));
    await t.pumpAndSettle();
    expect(find.text('Gallery 2'), findsOneWidget);

    await t.tap(find.byTooltip('Search history'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'gallery 1');
    await t.pumpAndSettle();
    expect(find.text('Gallery 1'), findsOneWidget);
    expect(find.text('Gallery 0'), findsNothing);
    expect(find.text('Gallery 2'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a bar search opens without covering the other buttons: nothing before it finds its button, and in the iOS style no box over half the capsule', (t) async {
    await start(t, size: const Size(1180, 820));
    app.settings
      ..set('ui.style', 'ios')
      ..set('theme.motion', 'on')
      ..nav = ['history', 'library', 'settings'];
    for (var i = 0; i < 3; i++) {
      app.history.record(g(i), 2);
    }
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    final boxes = find.descendant(of: find.byType(BarSearch), matching: find.byType(ColoredBox));
    await t.tap(find.byTooltip('Search history'));
    await t.pump();
    expect(boxes, findsNothing, reason: 'its first frame guessed the button and hid Clear history');
    for (var i = 0; i < 12; i++) {
      await t.pump(const Duration(milliseconds: 16));
      final full = t.getRect(find.byType(BarSearch)).width;
      for (final e in boxes.evaluate()) {
        expect(e.size!.width, closeTo(full, .5), reason: 'frame $i: a box over part of the bar');
      }
    }
    await t.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('category pages list what applies; search finds every option', (t) async {
    await start(t);
    app.settings.nav = ['settings', 'library'];
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    openSettings('Appearance');
    await t.pumpAndSettle();
    await moreOptions(t);
    expect(find.text('Back button in a section'), findsOneWidget);
    expect(find.text('Show feeds in the sidebar'), findsNothing);
    for (final c in ['Cover grid', 'Title page', 'Reader', 'Search', 'Navigation', 'Feeds', 'Library', 'Privacy', 'Network', 'Backup and reset']) {
      openSettings(c);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull, reason: c);
    }
    nav.settingsCategory.value = null;
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'feeds in the sidebar');
    await t.pumpAndSettle();
    expect(find.text('Show feeds in the sidebar'), findsOneWidget);
    // Choices open as a sheet.
    await t.enterText(find.byType(TextField), 'volume buttons');
    await t.pumpAndSettle();
    await t.tap(find.text('Volume buttons'));
    await t.pumpAndSettle();
    await t.tap(find.text('Turn pages, down = next'));
    await t.pumpAndSettle();
    expect(app.settings.s('reader.volumeKeys'), 'down');
    expect(find.byTooltip('Reset to default'), findsOneWidget);
    // Picking the default again is the same as resetting.
    await t.tap(find.text('Volume buttons'));
    await t.pumpAndSettle();
    await t.tap(find.text('Change the volume'));
    await t.pumpAndSettle();
    expect(app.settings.isDefault('reader.volumeKeys'), isTrue);
    expect(find.byTooltip('Reset to default'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('search and gallery page fit small screens with large text', (t) async {
    await start(t, size: const Size(320, 620));
    app.settings
      ..set('theme.textScale', 1.4)
      ..recent = [FeedTab('', 'gone', SearchQuery(text: 'abc'))];
    app.sources['pills'] = PillSource();
    for (final w in <Widget>[const SearchScreen(), DetailScreen(g(1))]) {
      await t.pumpWidget(MaterialApp(home: w));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull, reason: '$w');
    }
    for (final (k, v) in [('detail.cover', 'large'), ('detail.cover', 'none'), ('detail.tagLabels', 'side'), ('detail.bar', false)]) {
      app.settings.set(k, v);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull, reason: '$k $v');
    }
    app.settings.set('detail.tagTap', 'menu');
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('glasses'));
    await t.tap(find.text('glasses'));
    await t.pumpAndSettle();
    expect(find.text('Always allow'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  for (final size in const [Size(375, 834), Size(1180, 820)]) {
    testWidgets('settings: a page opens at its top after another was left at its end (${size.width.round()} wide)', (t) async {
      await start(t, size: size);
      app.settings.nav = ['settings', 'library'];
      await t.pumpWidget(const ReaderApp());
      ScrollPosition page(String row) => Scrollable.of(t.element(find.text(row))).position;
      openSettings('Appearance');
      await t.pumpAndSettle();
      await moreOptions(t);
      final p = page('Back button in a section')..jumpTo(500);
      await t.pumpAndSettle();
      expect(p.pixels, greaterThan(300));
      if (size.width < 800) {
        await t.binding.handlePopRoute();
        // Tapped soon after: the search box on the list took a second to undo it.
        await t.pump();
        await t.pump(const Duration(milliseconds: 300));
      }
      for (final (category, row) in [('Cover grid', size.width < 600 ? 'Covers per row' : 'Cover width'), ('Reader', 'Reading mode'), ('Appearance', 'Accent color')]) {
        openSettings(category);
        await t.pumpAndSettle();
        expect(page(row).pixels, 0, reason: category);
      }
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('settings: back from a page returns to the same place in the list', (t) async {
    await start(t);
    app.settings.nav = ['settings', 'library'];
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    expect(find.text('Shortcuts'), findsNothing); // keyboard only
    final list = find.descendant(of: find.byKey(const PageStorageKey('settings-list 0')), matching: find.byType(Scrollable));
    await t.drag(list, const Offset(0, -500));
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('Network'));
    await t.pumpAndSettle();
    double offset() => t.state<ScrollableState>(list).position.pixels;
    final before = offset();
    expect(before, greaterThan(100));
    await t.tap(find.text('Network'));
    await t.pumpAndSettle();
    expect(find.text('HTTP proxy'), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('Network'), findsOneWidget);
    expect(offset(), closeTo(before, 1));
    // Tapping Settings again goes back to the top.
    nav.go('settings');
    await t.pumpAndSettle();
    expect(offset(), 0);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a tap outside a text box puts the keyboard away; scrolling does not', (t) async {
    await start(t);
    app.settings.nav = ['blacklist', 'settings'];
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    final field = find.byType(TextField).first;
    bool focused() => t.widget<TextField>(field).focusNode?.hasFocus ?? FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<TextField>() != null;
    await t.tap(field);
    await t.pump();
    expect(focused(), isTrue);
    await t.dragFrom(const Offset(187, 500), const Offset(0, -120));
    await t.pumpAndSettle();
    expect(focused(), isTrue);
    await t.tapAt(const Offset(187, 500));
    await t.pumpAndSettle();
    expect(focused(), isFalse);
    app.settings.set('ui.tapOutside', false);
    await t.tap(field);
    await t.pump();
    await t.tapAt(const Offset(187, 500));
    await t.pumpAndSettle();
    expect(focused(), isTrue);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('scrolling a grid builds only the covers that come into view', (t) async {
    await start(t);
    final built = <int>[];
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: GalleryGrid(200, (i) {
      built.add(i);
      return Container(color: const Color(0xff808080), child: Text('$i'));
    }))));
    await t.pumpAndSettle();
    final first = built.toSet();
    built.clear();
    // A few pixels: nothing new comes into view (a cached row covers it).
    final drag = await t.startGesture(const Offset(180, 500));
    for (var i = 0; i < 5; i++) {
      await drag.moveBy(const Offset(0, -4));
      await t.pump();
    }
    await drag.up();
    await t.pumpAndSettle();
    expect(built.where(first.contains), isEmpty, reason: 'covers already built were built again');
    await t.pumpWidget(const SizedBox());
  });

  group('tablet', () {
    Future<void> resize(WidgetTester t, Size size) async {
      t.view.physicalSize = size;
      await t.pumpAndSettle();
      expect(t.takeException(), isNull, reason: '$size');
    }

    double readWidth(WidgetTester t) => t.getSize(find.widgetWithText(FilledButton, 'Read')).width;

    testWidgets('gallery page: cover beside the title and the buttons under it when there is room', (t) async {
      await start(t, size: const Size(1180, 820));
      final one = Gallery(source: 'none', id: '1', title: 'Gallery 1', pages: 9, thumb: 'http://127.0.0.1:9/cover.jpg');
      await t.pumpWidget(MaterialApp(home: DetailScreen(one)));
      await t.pumpAndSettle();
      Finder title() => find.byWidgetPredicate((w) => w is SelectableText && w.data == one.title);
      final cover = find.byType(Image).last;
      expect(t.getRect(title()).left, greaterThan(t.getRect(cover).right), reason: 'beside the cover');
      expect(t.getRect(find.widgetWithText(FilledButton, 'Read')).top, greaterThan(t.getRect(title()).bottom));
      expect(readWidth(t), lessThan(760));
      expect(t.widget<Scaffold>(find.byType(Scaffold)).bottomNavigationBar, isNull, reason: 'in sight already');
      await resize(t, const Size(820, 1180));
      expect(t.widget<Scaffold>(find.byType(Scaffold)).bottomNavigationBar, isNull);
      // A phone keeps the bar at the bottom.
      await resize(t, const Size(560, 900));
      expect(t.widget<Scaffold>(find.byType(Scaffold)).bottomNavigationBar, isNotNull);
      await resize(t, const Size(1180, 820));
      app.settings.set('ui.columns', false);
      await t.pumpAndSettle();
      expect(t.widget<Scaffold>(find.byType(Scaffold)).bottomNavigationBar, isNotNull, reason: 'one column, as a phone');
      app.settings.set('ui.columns', true);
      app.settings.set('theme.textScale', 1.8);
      for (final size in const [Size(1180, 820), Size(820, 1180), Size(1366, 1024)]) {
        for (final look in const ['large', 'side', 'none']) {
          app.settings.set('detail.cover', look);
          await resize(t, size);
        }
      }
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('navigation: tab bar at the top that turns into a sidebar; phones keep their bars', (t) async {
      await start(t, size: const Size(1180, 820));
      app.settings.set('theme.textScale', .7); // the test font is far wider than a real one
      await t.pumpWidget(const ReaderApp());
      await t.pumpAndSettle();
      expect(find.byType(NavigationBar), findsNothing);
      expect(find.byTooltip('Show sidebar'), findsOneWidget);
      // Every section, Settings at the trailing edge.
      expect(find.text('Filters'), findsOneWidget);
      await t.tap(find.text('Downloads'));
      await t.pumpAndSettle();
      expect(nav.current, 'downloads');
      await t.tap(find.byTooltip('Settings'));
      await t.pumpAndSettle();
      expect(nav.current, 'settings');
      // Portrait: still at the top, icons over labels so all of them fit.
      await resize(t, const Size(820, 1180));
      expect(find.byTooltip('Show sidebar'), findsOneWidget);
      expect(find.text('Filters'), findsOneWidget);
      // Long-press: a menu next to the tab, not a sheet from the bottom.
      await t.longPress(find.text('Downloads').first); // the settings list has one too
      await t.pumpAndSettle();
      expect(find.text('Pause all'), findsOneWidget);
      expect(find.byType(BottomSheet), findsNothing);
      expect(t.getRect(find.text('Pause all')).top, lessThan(400));
      await t.tapAt(const Offset(400, 1000));
      await t.pumpAndSettle();
      // The sidebar, and back; the choice is kept.
      await t.tap(find.byTooltip('Show sidebar'));
      await t.pumpAndSettle();
      expect(app.settings.s('nav.style'), 'sidebar');
      expect(find.byTooltip('Hide sidebar'), findsOneWidget);
      expect(find.text('Settings'), findsWidgets);
      await t.tap(find.byTooltip('Hide sidebar'));
      await t.pumpAndSettle();
      expect(app.settings.isDefault('nav.style'), isTrue);
      // Phones: rail in landscape, bottom bar in portrait.
      await resize(t, const Size(834, 375));
      expect(find.byType(NavigationRail), findsOneWidget);
      await resize(t, const Size(375, 834));
      expect(find.byType(NavigationDestination), findsNWidgets(5));
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('menus open next to what was touched; section titles are large', (t) async {
      await start(t, size: const Size(1180, 820));
      app.settings.nav = ['history', 'settings'];
      await t.pumpWidget(const ReaderApp());
      await t.pumpAndSettle();
      expect(t.getSize(find.text('History').last).height, greaterThan(30)); // large title
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('settings: the list stays beside the page in landscape', (t) async {
      await start(t, size: const Size(1180, 820));
      app.settings.nav = ['settings', 'library'];
      await t.pumpWidget(const ReaderApp());
      await t.pumpAndSettle();
      expect(find.text('Cover grid'), findsOneWidget);
      expect(find.text('Pure black background'), findsOneWidget); // Appearance is open
      await t.tap(find.text('Reader'));
      await t.pumpAndSettle();
      expect(find.text('Two pages side by side'), findsOneWidget);
      expect(find.text('Cover grid'), findsOneWidget);
      // iPad portrait still has room; a narrower window doesn't: list, then page.
      await resize(t, const Size(820, 1180));
      expect(find.text('Cover grid'), findsOneWidget);
      await resize(t, const Size(700, 1000));
      expect(find.text('Cover grid'), findsNothing);
      expect(find.text('Two pages side by side'), findsOneWidget);
      app.settings.set('ui.columns', false);
      await resize(t, const Size(1180, 820));
      expect(find.text('Cover grid'), findsNothing);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('reader: two pages in landscape on tablets only, by default', (t) async {
      Future<String> pages(Size size) async {
        t.view.physicalSize = size;
        await t.pump(const Duration(seconds: 1));
        await t.tapAt(Offset(size.width / 2, size.height / 2));
        await t.pump(const Duration(milliseconds: 400));
        final label = find.text('Two pages').evaluate().isNotEmpty ? 'two' : 'one';
        await t.tapAt(Offset(size.width / 2, size.height / 2));
        await t.pump(const Duration(milliseconds: 400));
        return label;
      }

      await start(t, size: const Size(1180, 820));
      await t.pumpWidget(reader());
      await t.pump();
      expect(await pages(const Size(1180, 820)), 'two');
      expect(await pages(const Size(820, 1180)), 'one');
      expect(await pages(const Size(834, 375)), 'one'); // phone in landscape
      app.settings.set('reader.double', 'landscape');
      expect(await pages(const Size(834, 375)), 'two');
      app.settings.set('reader.double', 'never');
      expect(await pages(const Size(1180, 820)), 'one');
      await t.pumpWidget(const SizedBox());
    });
  });

  testWidgets('bars hide while scrolling down and return', (t) async {
    await start(t);
    app.settings.nav = ['settings', 'library'];
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    openSettings('Appearance');
    await t.pumpAndSettle();
    await moreOptions(t);
    double bar() => t.getSize(find.byType(HidingBar)).height;
    final full = bar();
    expect(full, greaterThan(40));
    await t.drag(find.byType(SingleChildScrollView).last, const Offset(0, -300));
    await t.pumpAndSettle();
    expect(bar(), 0);
    await t.drag(find.byType(SingleChildScrollView).last, const Offset(0, 100));
    await t.pumpAndSettle();
    expect(bar(), full);
    app.settings.set('ui.hideBars', false);
    await t.drag(find.byType(SingleChildScrollView).last, const Offset(0, -300));
    await t.pumpAndSettle();
    expect(bar(), full);
    await t.pumpWidget(const SizedBox());
  });

  group('iPhone style', () {
    Future<void> ios(WidgetTester t, {Size size = const Size(393, 852)}) async {
      await start(t, size: size);
      app.settings
        ..set('ui.style', 'ios')
        ..set('theme.textScale', .7); // the test font is far wider than a real one
    }

    testWidgets('floating tab bar with Search apart, More as a menu, a slim bar in landscape', (t) async {
      await ios(t);
      await t.pumpWidget(const ReaderApp());
      await t.pumpAndSettle();
      expect(Theme.of(t.element(find.byType(Scaffold).first)).platform, TargetPlatform.iOS);
      expect(find.byType(NavigationBar), findsNothing);
      expect(find.byTooltip('Search'), findsOneWidget); // the bar's; the library's is 'Search the library'
      await t.tap(find.text('More'));
      await t.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      await t.tap(find.text('Filters'));
      await t.pumpAndSettle();
      expect(nav.current, 'blacklist');
      expect(find.text('More'), findsOneWidget, reason: 'the tab keeps its name on a page opened from it');
      expect(t.getSemantics(find.text('More')).flagsCollection.isSelected, Tristate.isTrue);
      // Search isn't in the default bar: the button searches from Browse.
      await t.tap(find.byTooltip('Search'));
      await t.pumpAndSettle();
      expect(nav.current, 'home');
      expect(find.byType(SearchScreen), findsOneWidget);
      t.view.physicalSize = const Size(852, 393);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.byType(NavigationRail), findsNothing);
      expect(find.text('Downloads'), findsOneWidget); // under More in portrait
      // Android style keeps the Material bar.
      app.settings.set('ui.style', 'material');
      t.view.physicalSize = const Size(393, 852);
      await t.pumpAndSettle();
      expect(find.byType(NavigationBar), findsOneWidget);
      nav.go('settings');
      await t.pumpAndSettle();
      expect(find.descendant(of: find.byType(NavigationBar), matching: find.text('More')), findsOneWidget);
      expect(find.descendant(of: find.byType(NavigationBar), matching: find.text('Settings')), findsNothing);
      expect(t.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex, 4);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('large title shrinks into the bar when the page scrolls', (t) async {
      await ios(t);
      app.settings.nav = ['settings', 'history'];
      await t.pumpWidget(const ReaderApp());
      await t.pumpAndSettle();
      double small() => t.widget<AnimatedOpacity>(find.ancestor(of: find.text('Settings').first, matching: find.byType(AnimatedOpacity))).opacity;
      expect(small(), 0);
      await t.drag(find.text('Appearance'), const Offset(0, -300));
      await t.pumpAndSettle();
      expect(small(), 1);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('an iOS alert stacks its buttons when a label needs the width, and cuts neither', (t) async {
      await realFonts(t);
      await ios(t);
      Future<(Rect, Rect)> open(String ok) async {
        await t.pumpWidget(MaterialApp(
          key: UniqueKey(),
          theme: ThemeData(fontFamily: 'Roboto'),
          home: Builder(builder: (c) => TextButton(onPressed: () => confirm(c, 'Undo the import?', 'They leave.', ok: ok), child: const Text('go'))),
        ));
        await t.tap(find.text('go'));
        await t.pumpAndSettle();
        expect(t.renderObject<RenderParagraph>(find.text(ok)).didExceedMaxLines, isFalse);
        return (t.getRect(find.text('Cancel')), t.getRect(find.text(ok)));
      }

      var (no, yes) = await open('Delete');
      expect((no.center.dy == yes.center.dy, no.right < yes.left), (true, true));
      (no, yes) = await open('Remove 1200 titles');
      expect(yes.bottom < no.top, isTrue);
    });

    testWidgets('confirmations look like iOS alerts', (t) async {
      await ios(t);
      bool? said;
      await t.pumpWidget(MaterialApp(
        home: Builder(
          builder: (c) => TextButton(
              onPressed: () async => said = await confirm(c, 'Delete?', 'Gone for good.', ok: 'Delete', danger: true), child: const Text('go')),
        ),
      ));
      await t.tap(find.text('go'));
      await t.pumpAndSettle();
      expect(find.byType(IosAlert), findsOneWidget);
      await t.tap(find.text('Delete'));
      await t.pumpAndSettle();
      expect(said, isTrue);
      app.settings.set('ui.style', 'material');
      await t.tap(find.text('go'));
      await t.pumpAndSettle();
      expect(find.byType(IosAlert), findsNothing);
      expect(find.byType(AlertDialog), findsOneWidget);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(said, isFalse);
    });
  });

  testWidgets('the bottom bar moves with the finger, without animating under it, and settles when it lifts', (t) async {
    await start(t);
    app.settings.nav = ['settings', 'library'];
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    openSettings('Appearance');
    await t.pumpAndSettle();
    double bar() => t.getSize(find.byType(HidingBar)).height;
    final list = find.byType(SingleChildScrollView).last;
    final pos = Scrollable.of(t.element(find.descendant(of: list, matching: find.byType(Column)).first)).position;
    final full = bar();
    final g = await t.startGesture(t.getCenter(list));
    // Past the touch slop, in steps like a finger: one 30 px jump over a switch row went to the switch.
    for (var i = 0; i < 3; i++) {
      await g.moveBy(const Offset(0, -10));
      await t.pump();
    }
    final (h0, p0) = (bar(), pos.pixels);
    expect(h0, lessThan(full));
    await g.moveBy(const Offset(0, -12));
    await t.pump();
    expect(pos.pixels - p0, closeTo(12, .01));
    expect(bar(), closeTo(h0 - 12, .01), reason: 'in step with the list');
    // An animation would move it between touch events, in frames where the list stands still.
    final h1 = bar();
    await t.pump(const Duration(milliseconds: 16));
    expect(bar(), h1);
    await g.up();
    await t.pumpAndSettle();
    expect(bar(), anyOf(0, full), reason: 'never left halfway');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a page whose server asks for a long wait says how long at once, and Retry sends nothing before then', (t) async {
    await start(t);
    app.sources['slow'] = SlowSource();
    addTearDown(() => app.sources.remove('slow'));
    final gate = _LongWait(DateTime.now().add(const Duration(hours: 1)));
    app.net.gate = gate;
    await t.pumpWidget(MaterialApp(home: ReaderScreen(Gallery(source: 'slow', id: '1', title: 'S', pages: 1))));
    for (var i = 0; i < 10; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump();
    }
    expect(find.textContaining('img.test asks to wait 60 min'), findsOneWidget);
    expect(gate.asked, 1);
    await t.tap(find.text('Retry'));
    for (var i = 0; i < 10; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump();
    }
    expect(find.textContaining('img.test asks to wait 60 min'), findsOneWidget);
    expect(gate.asked, 2);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a download whose site asks for a long wait says until when, and doesn\'t keep Hon running', (t) async {
    await start(t);
    app.sources['slow'] = _AsksToWait(DateTime.now().add(const Duration(hours: 1)));
    addTearDown(() => app.sources.remove('slow'));
    final shown = <String?>[];
    final keep = KeepRunning(app.downloads, app.settings, shown.add);
    addTearDown(keep.dispose);
    nav.downloadsView.value = 'queue';
    await t.pumpWidget(const MaterialApp(home: DownloadsScreen()));
    app.downloads.add(Gallery(source: 'slow', id: '1', title: 'S', pages: 1));
    for (var i = 0; i < 10; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump();
    }
    expect(find.textContaining('The site asks to wait until'), findsOneWidget);
    expect(shown.last, isNull);
    expect(shown, contains('1 download left'));
    app.downloads.cancelUnfinished();
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('progress says when a site\'s request limit holds it up, and how long', (t) async {
    await start(t);
    final slow = SlowSource();
    app.sources['slow'] = slow;
    addTearDown(() => app.sources.remove('slow'));
    await t.pumpWidget(MaterialApp(home: Scaffold(body: WaitingText('375 found, 375 queued…', slow))));
    await t.pump(const Duration(seconds: 1));
    expect(find.text('375 found, 375 queued…'), findsOneWidget, reason: 'nothing to say while nothing waits');
    slow.wait = const Duration(seconds: 40);
    await t.pump(const Duration(seconds: 1));
    expect(find.text("375 found, 375 queued… Waiting for Slow site's request limit, about 40 s."), findsOneWidget);
    // The search spinner asks the app, which counts extensions' waits too.
    expect(app.waiting, const Duration(seconds: 40));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('going back from a page brings the bars back, even to a list too short to scroll', (t) async {
    await start(t);
    app.settings.set('ui.hideBars', true);
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    final section = nav.keys[nav.current]!.currentState!;
    section.push(MaterialPageRoute<void>(
      builder: (_) => Scaffold(body: ListView(children: [for (var i = 0; i < 80; i++) ListTile(title: Text('row $i'))])),
    ));
    await t.pumpAndSettle();
    await t.drag(find.text('row 3'), const Offset(0, -400));
    await t.pumpAndSettle();
    expect(nav.bars.value, isFalse);
    section.pop();
    await t.pumpAndSettle();
    expect(nav.bars.value, isTrue);
    await t.pumpWidget(const SizedBox());
  });

  for (final style in ['material', 'ios']) {
    testWidgets('$style: the bar still folds after a page that covered the whole app', (t) async {
      await start(t);
      app.settings
        ..set('ui.hideBars', true)
        ..set('ui.style', style)
        ..nav = ['history', 'home', 'search', 'settings'];
      final tags = [for (var i = 0; i < 100; i++) Tag.parse('tag:t$i')];
      app.history.record(Gallery(source: 'none', id: '0', title: 'Gallery 0', pages: 9, tags: tags), 0);
      await t.pumpWidget(const ReaderApp());
      await t.pumpAndSettle();
      // As the reader does: a page on the root navigator, over the shell and its bar.
      final root = Navigator.of(t.element(find.text('Gallery 0')), rootNavigator: true);
      root.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('covering'))));
      await t.pumpAndSettle();
      root.pop();
      await t.pumpAndSettle();
      await t.tap(find.text('Gallery 0'));
      await t.pumpAndSettle();
      await openTags(t);
      await t.drag(find.text('t5'), const Offset(0, -400));
      await t.pumpAndSettle();
      expect(nav.bars.hidden, 1);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('$style: the floating buttons stay clear of the gesture pill when the bar folds', (t) async {
      await start(t);
      // A phone with gesture navigation.
      t.view.padding = const FakeViewPadding(bottom: 48);
      t.view.viewPadding = const FakeViewPadding(bottom: 48);
      app.settings
        ..set('ui.hideBars', true)
        ..set('ui.style', style)
        ..nav = ['history', 'home', 'search', 'settings'];
      final tags = [for (var i = 0; i < 100; i++) Tag.parse('tag:t$i')];
      app.history.record(Gallery(source: 'none', id: '0', title: 'Gallery 0', pages: 9, tags: tags), 0);
      await t.pumpWidget(const ReaderApp());
      await t.pumpAndSettle();
      await t.tap(find.text('Gallery 0'));
      await t.pumpAndSettle();
      await openTags(t);
      final buttons = find.descendant(of: find.byType(UncoveredBottom), matching: find.byType(FilledButton)).first;
      final bar = find.byType(HidingBar);
      expect(t.getBottomLeft(buttons).dy, lessThanOrEqualTo(t.getTopLeft(bar).dy), reason: 'above the shown bar');
      await t.drag(find.text('t5'), const Offset(0, -400));
      await t.pumpAndSettle();
      expect(nav.bars.hidden, 1);
      expect(t.getBottomLeft(buttons).dy, lessThanOrEqualTo(834 - 48), reason: 'above the gesture pill');
      await t.drag(find.text('t40'), const Offset(0, 300));
      await t.pumpAndSettle();
      expect(nav.bars.hidden, 0);
      expect(t.getBottomLeft(buttons).dy, lessThanOrEqualTo(t.getTopLeft(bar).dy), reason: 'back above the bar');
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('$style: back from a scrolled gallery page shows the bar over a short history', (t) async {
      await start(t);
      app.settings
        ..set('ui.hideBars', true)
        ..set('ui.style', style)
        ..nav = ['history', 'home', 'search', 'settings'];
      final tags = [for (var i = 0; i < 100; i++) Tag.parse('tag:t$i')];
      for (var i = 0; i < 2; i++) {
        app.history.record(Gallery(source: 'none', id: '$i', title: 'Gallery $i', pages: 9, tags: tags), 0);
      }
      await t.pumpWidget(const ReaderApp());
      await t.pumpAndSettle();
      await t.tap(find.text('Gallery 0'));
      await t.pumpAndSettle();
      await openTags(t);
      await t.drag(find.text('t5'), const Offset(0, -500));
      await t.pumpAndSettle();
      expect(nav.bars.value, isFalse, reason: 'the gallery page hides the bar while scrolling down');
      await t.tap(find.byType(BackButton));
      await t.pumpAndSettle();
      expect(find.text('Gallery 1'), findsOneWidget);
      expect(nav.bars.value, isTrue);
      final align = t.widget<AnimatedAlign>(find.descendant(of: find.byType(HidingBar), matching: find.byType(AnimatedAlign)));
      expect(align.heightFactor, 1);
      await t.pumpWidget(const SizedBox());
    });
  }

  group('series', () {
    final layouts = <String, (Size, Map<String, Object>)>{
      'phone': (const Size(375, 834), {}),
      'phone, iOS': (const Size(375, 834), {'ui.style': 'ios'}),
      'tablet': (const Size(1180, 820), {'ui.style': 'ios'}),
      'desktop 1400': (const Size(1400, 880), {'ui.layout': 'desktop'}),
      'desktop 940': (const Size(940, 800), {'ui.layout': 'desktop'}),
      'desktop 640': (const Size(640, 800), {'ui.layout': 'desktop'}),
    };
    for (final MapEntry(key: name, value: (size, opts)) in layouts.entries) {
      testWidgets('gallery page lists chapters and continues after the one finished: $name', (t) async {
        await start(t, size: size);
        for (final MapEntry(:key, :value) in opts.entries) {
          app.settings.set(key, value);
        }
        app.sources['ch'] = ChapterSource();
        final s = ChapterSource.series;
        app.history.record(s.chapterOf(s.chapters[0]), 3);
        await t.pumpWidget(MaterialApp(home: DetailScreen(Gallery(source: 'ch', id: 's', title: 'A long running series', kind: 'series'))));
        await settle(t);
        expect(t.takeException(), isNull);
        expect(find.textContaining('Chapters (3)'), findsOneWidget);
        expect(readLabel('Continue: The middle one'), findsWidgets);
        // Newest first by default.
        await t.scrollUntilVisible(find.text('Chapter 1'), 200, scrollable: find.byType(Scrollable).last);
        expect(t.getTopLeft(find.text('Chapter 3')).dy, lessThan(t.getTopLeft(find.text('Chapter 1')).dy));
        app.settings.set('detail.chapterOrder', 'oldest');
        await settle(t);
        expect(t.getTopLeft(find.text('Chapter 3')).dy, greaterThan(t.getTopLeft(find.text('Chapter 1')).dy));
        expect(find.byWidgetPredicate((w) => w is RowIconButton && w.tooltip == 'Download'), findsNWidgets(3));
        expect(t.takeException(), isNull);
        // Opening a chapter records it in the history this page listens to.
        await t.tap(find.text('Chapter 3'));
        await settle(t);
        expect(find.byType(ReaderScreen), findsOneWidget);
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox());
      });
    }

    testWidgets('the download button only offers chapters that are not saved or queued', (t) async {
      await start(t, size: const Size(375, 834));
      app.sources['ch'] = ChapterSource();
      final s = ChapterSource.series;
      app.downloads.setPaused(true);
      await t.pumpWidget(MaterialApp(home: DetailScreen(Gallery(source: 'ch', id: 's', title: 'A long running series', kind: 'series'))));
      await settle(t);
      expect(find.byTooltip('Download all chapters'), findsOneWidget);
      app.downloads.tasks.addAll([for (final c in s.chapters.skip(1)) DlTask(s.chapterOf(c), DlStatus.paused)]);
      app.downloads.setPaused(true);
      await settle(t);
      expect(find.byTooltip('Download 1 chapter'), findsOneWidget);
      app.downloads.tasks.add(DlTask(s.chapterOf(s.chapters.first), DlStatus.paused));
      app.downloads.setPaused(true);
      await settle(t);
      expect(find.byTooltip(RegExp('^Download ')), findsNothing, reason: 'everything is already on its way');
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('chapters can be picked together and marked read or unread', (t) async {
      // Wide enough for the bar's buttons in the test font.
      await start(t, size: const Size(520, 900));
      app.sources['ch'] = ChapterSource();
      final s = ChapterSource.series;
      await t.pumpWidget(MaterialApp(home: DetailScreen(Gallery(source: 'ch', id: 's', title: 'A long running series', kind: 'series'))));
      await settle(t);
      expect(readLabel('Read: Chapter 1'), findsOneWidget);

      // Long-press shows the chapter's actions; Select there starts picking, and a long-press
      // then picks the range up to it.
      await t.longPress(find.text('Chapter 1'));
      await settle(t);
      await t.tap(find.text('Select'));
      await settle(t);
      expect(find.text('1 selected'), findsOneWidget);
      await t.longPress(find.text('The middle one'));
      await settle(t);
      expect(find.text('2 selected'), findsOneWidget);
      await t.tap(find.byTooltip('Mark as read'));
      await settle(t);
      expect(find.textContaining('selected'), findsNothing);
      expect((await app.history.everything()).values.map((e) => e.marked), [true, true]);
      expect(app.history.latest, isEmpty, reason: 'History lists readings, not marks');
      expect(readLabel('Continue: Chapter 3'), findsOneWidget, reason: 'the first chapter not read');

      // A chapter being read is picked up again, even before marked ones.
      app.history.record(s.chapterOf(s.chapters[2]), 1);
      app.history.markUnread([s.chapterOf(s.chapters[1])]);
      await settle(t);
      expect(readLabel('Continue: Chapter 3'), findsOneWidget);
      expect(find.text('Page 2 of 4  ·  2026-03-01'), findsOneWidget);
      app.settings.set('detail.chapterLongPress', 'select');
      await t.longPress(find.text('Chapter 3'));
      await settle(t);
      await t.tap(find.byTooltip('Mark as read'));
      await settle(t);
      app.settings.set('detail.chapterLongPress', 'menu');
      expect((await app.history.everything())[s.chapterOf(s.chapters[2]).key]!.page, 3, reason: 'a reading moves to its end');
      expect(readLabel('Continue: The middle one'), findsOneWidget, reason: 'unread again, so next after the last reading');

      // The menu (long-press, or right-click on a computer) marks everything before a chapter.
      app.history.clear();
      await settle(t);
      await t.longPress(find.text('Chapter 3'));
      await settle(t);
      await t.tap(find.text('Mark earlier ones as read'));
      await settle(t);
      expect((await app.history.everything()).keys.toSet(), {for (final c in s.chapters.take(2)) s.chapterOf(c).key});

      // Select all from the list's header.
      await t.tap(find.text('Select all'));
      await settle(t);
      expect(find.text('3 selected'), findsOneWidget);
      await t.tap(find.byTooltip('Mark as unread'));
      await settle(t);
      expect((await app.history.everything()), isEmpty);

      app.settings.set('priv.history', false);
      await t.longPress(find.text('Chapter 1'));
      await settle(t);
      await t.tap(find.text('Mark as read'));
      await settle(t);
      expect((await app.history.everything()), isEmpty);
      expect(find.textContaining('History is off'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('the end of the page scrolls out from under the floating buttons', (t) async {
      await start(t, size: const Size(375, 834));
      app.sources['ch'] = ChapterSource();
      await t.pumpWidget(MaterialApp(home: DetailScreen(Gallery(source: 'ch', id: 's', title: 'A long running series', kind: 'series'))));
      await settle(t);
      final list = find.byType(CustomScrollView);
      expect(t.getBottomLeft(list).dy, 834, reason: 'the page runs under the buttons, with no strip behind them');
      await t.drag(list, const Offset(0, -5000));
      await settle(t);
      final buttons = t.getTopLeft(find.byType(FilledButton).last).dy;
      final last = find.descendant(of: list, matching: find.byType(Text)).evaluate().map((e) => t.getBottomLeft(find.byWidget(e.widget)).dy);
      expect(last.reduce(max), lessThan(buttons));
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('a long series builds only the chapters on screen', (t) async {
      await start(t, size: const Size(375, 834));
      final long = Gallery(source: 'ch', id: 's', title: 'Very long', kind: 'series', chapters: [
        for (var i = 1; i <= 600; i++) Chapter(id: 'c$i', title: '', number: i.toDouble(), pages: 20),
      ]);
      app.sources['ch'] = LongSource(long);
      await t.pumpWidget(MaterialApp(home: DetailScreen(Gallery(source: 'ch', id: 's', title: 'Very long', kind: 'series'))));
      await settle(t);
      expect(find.textContaining('Chapters (600)'), findsOneWidget);
      final built = find.textContaining(RegExp(r'^Chapter \d+$')).evaluate().length;
      expect(built, inInclusiveRange(1, 40), reason: 'rows off screen are not built');
      // Newest first: chapter 1 is the last row, with the rest of the page below it.
      await t.scrollUntilVisible(find.text('Chapter 1'), 2000, scrollable: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).last);
      expect(find.textContaining(RegExp(r'^Chapter \d+$')).evaluate().length, inInclusiveRange(1, 40));
      await t.tap(find.text('About').hitTestable());
      await settle(t);
      expect(find.textContaining(RegExp(r'^Chapter \d+$')), findsNothing, reason: 'About shows no chapters');
      expect(find.text('Information'), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('page turns reach history listeners once the reader closes', (t) async {
      await start(t);
      var heard = 0;
      void count() => heard++;
      app.history.addListener(count);
      addTearDown(() => app.history.removeListener(count));
      final g = Gallery(source: 'none', id: 'q', title: 'Q', pages: 9);
      app.history.record(g, 0, quiet: true);
      expect(heard, 1, reason: 'a new entry changes the order, so it is heard at once');
      app.history.record(g, 1, quiet: true);
      app.history.record(g, 2, quiet: true);
      expect((heard, (await app.history.everything())[g.key]!.page), (1, 2));
      app.history.settle();
      app.history.settle();
      expect(heard, 2);
    });

    testWidgets('where reading stops at the end of a chapter, the gap after it opens the next', (t) async {
      await start(t);
      app.settings.set('reader.runOn', false);
      var loads = 0;
      Future<Neighbour?> neighbours(Gallery g, int d) async => d < 0 || g.id == '2'
          ? null
          : Neighbour(
              label: 'Chapter 2',
              load: () async {
                loads++;
                return (gallery: Gallery(source: 'none', id: '2', title: 'Second', pages: 2), pages: [for (var i = 0; i < 2; i++) FilePage(File('/nonexistent/2-$i.png'))]);
              },
            );
      await t.pumpWidget(MaterialApp(
          home: ReaderScreen(Gallery(source: 'none', id: '1', title: 'Reading', pages: 3), chapters: neighbours, start: 2,
              pages: [for (var i = 0; i < 3; i++) FilePage(File('/nonexistent/$i.png'))])));
      await settle(t);
      expect(find.text('Next: Chapter 2'), findsNothing, reason: 'on the last page, not yet past it');
      await t.tapAt(const Offset(360, 400));
      await settle(t);
      expect(find.text('Next: Chapter 2'), findsOneWidget, reason: 'past the last page, the gap');
      expect(loads, 0, reason: 'nothing loads until asked');
      await t.tap(find.text('Next: Chapter 2'));
      await settle(t);
      expect(loads, 1);
      await t.tapAt(const Offset(187, 400));
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text('Second'), findsOneWidget, reason: 'the next chapter, from its first page');
      expect(find.text('1'), findsWidgets);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  });

  for (final (name, size, style) in const [('desktop', Size(1400, 880), ''), ('phone', Size(375, 834), 'material'), ('iPhone', Size(375, 834), 'ios')]) {
    testWidgets('downloads: cancel all, after asking ($name)', (t) async {
      await start(t, size: size);
      if (style.isEmpty) {
        app.settings.set('ui.layout', 'desktop');
      } else {
        app.settings.set('ui.style', style);
      }
      app.downloads.setPaused(true);
      for (var i = 0; i < 30; i++) {
        app.downloads.add(Gallery(source: 'none', id: '$i', title: 'G$i', pages: 2));
      }
      nav.downloadsView.value = null; // opens on the queue: something is waiting
      await t.pumpWidget(const MaterialApp(home: DownloadsScreen()));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('More'));
      await t.pumpAndSettle();
      await t.tap(find.text('Cancel all…'));
      await t.pumpAndSettle();
      expect(find.text('Cancel 30 downloads?'), findsOneWidget);
      await t.tap(find.text('Cancel all').last);
      await t.pumpAndSettle();
      expect(app.downloads.tasks, isEmpty);
      expect(find.text('No downloads here'), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }
}

/// All of a gallery page's tags, as More under them shows them.
Future<void> openTags(WidgetTester t) async {
  await t.tap(find.descendant(of: find.byType(FoldLink), matching: find.byTooltip('More')));
  await t.pumpAndSettle();
}
