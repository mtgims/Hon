import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/library.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/query.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/core/settings.dart';
import 'package:hon/main.dart';
import 'package:hon/sources/source.dart';
import 'package:hon/ui/desktop.dart';
import 'package:hon/ui/detail_screen.dart';
import 'package:hon/ui/feed.dart';
import 'package:hon/ui/gallery_card.dart';
import 'package:hon/ui/lists.dart';
import 'package:hon/ui/reader_screen.dart';
import 'package:hon/ui/search_screen.dart';
import 'package:hon/ui/settings_screen.dart';
import 'package:hon/ui/shell.dart';
import 'package:hon/ui/widgets.dart';
import 'package:material_ui/material_ui.dart';

Future<void> start(WidgetTester t, {Size size = const Size(375, 834)}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.runAsync(() async {
    settingsCategory.value = null;
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.existsSync() ? d.deleteSync(recursive: true) : null);
    app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
  });
  app.settings
    ..set('ui.layout', 'touch')
    ..set('theme.animations', false);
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

Gallery g(int i) => Gallery(source: 'none', id: '$i', title: 'Gallery $i', pages: 9, tags: [Tag.parse('tag:glasses')]);

Widget reader() => MaterialApp(
    home: ReaderScreen(Gallery(source: 'none', id: '1', title: 'Reading', pages: 6), pages: [for (var i = 0; i < 6; i++) FilePage(File('/nonexistent/$i.png'))]));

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

void main() {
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
    expect((nav.current, settingsCategory.value), ('settings', null));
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

  testWidgets('covers: long-press sheet, select several, back clears, pinch resizes', (t) async {
    await start(t);
    await t.pumpWidget(MaterialApp(home: Scaffold(body: Feed((_) async => ResultPage([for (var i = 0; i < 12; i++) g(i)])))));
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
    await pinch(t, const Offset(180, 400), 260, 190);
    await t.pumpAndSettle();
    expect(width(), lessThan(two * .8));
    await pinch(t, const Offset(180, 400), 100, 140);
    await t.pumpAndSettle();
    expect(width(), closeTo(two, 1));
    app.settings.set('grid.pinch', false);
    await pinch(t, const Offset(180, 400), 260, 120);
    await t.pumpAndSettle();
    expect(width(), closeTo(two, 1));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('reader: sides turn pages at once, the middle waits for a double-tap', (t) async {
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
    await t.pump(const Duration(milliseconds: 50));
    expect(find.text('Reading'), findsNothing);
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

  testWidgets('reader: volume buttons only when asked, slider jumps on release, sleep and rotation', (t) async {
    await start(t);
    final window = <String>[], platform = <String>[];
    final m = t.binding.defaultBinaryMessenger;
    m.setMockMethodCallHandler(const MethodChannel('hon/window'), (c) async {
      window.add('${c.method} ${c.arguments}');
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
    expect(app.history.entries.values.single.page, 1); // not yet
    await drag.up();
    await settle(t);
    expect(app.history.entries.values.single.page, 5);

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
    expect(app.history.entries.keys, isNot(contains(g(1).key)));
    await t.tap(find.text('Undo'));
    await t.pumpAndSettle();
    expect(find.text('Gallery 1'), findsOneWidget);
    expect(app.history.entries[g(1).key]?.page, 1);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('category pages list what applies; search finds every option', (t) async {
    await start(t);
    app.settings.nav = ['settings', 'library'];
    await t.pumpWidget(const ReaderApp());
    await t.pump();
    openSettings('Appearance');
    await t.pumpAndSettle();
    expect(find.text('Back button in a section'), findsOneWidget);
    expect(find.text('Show home tabs in the sidebar'), findsNothing);
    for (final c in ['Gallery grid', 'Gallery page', 'Reader', 'Search', 'Navigation', 'Home tabs', 'Privacy', 'Network', 'Backup and reset']) {
      openSettings(c);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull, reason: c);
    }
    settingsCategory.value = null;
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'home tabs in the sidebar');
    await t.pumpAndSettle();
    expect(find.text('Show home tabs in the sidebar'), findsOneWidget);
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

  testWidgets('settings: back from a page returns to the same place in the list', (t) async {
    await start(t);
    app.settings.nav = ['settings', 'library'];
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    expect(find.text('Shortcuts'), findsNothing); // keyboard only
    final list = find.descendant(of: find.byKey(const PageStorageKey('settings-list')), matching: find.byType(Scrollable));
    await t.drag(list, const Offset(0, -500));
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

  group('tablet', () {
    Future<void> resize(WidgetTester t, Size size) async {
      t.view.physicalSize = size;
      await t.pumpAndSettle();
      expect(t.takeException(), isNull, reason: '$size');
    }

    double readWidth(WidgetTester t) => t.getSize(find.widgetWithText(FilledButton, 'Read')).width;

    testWidgets('gallery page: cover and buttons beside the details when there is room', (t) async {
      await start(t, size: const Size(1180, 820));
      await t.pumpWidget(MaterialApp(home: DetailScreen(g(1))));
      await t.pumpAndSettle();
      expect(readWidth(t), lessThan(400));
      expect(t.widget<Scaffold>(find.byType(Scaffold)).bottomNavigationBar, isNull);
      await resize(t, const Size(820, 1180));
      expect(readWidth(t), lessThan(400));
      // A phone keeps the bar at the bottom.
      await resize(t, const Size(600, 900));
      expect(t.widget<Scaffold>(find.byType(Scaffold)).bottomNavigationBar, isNotNull);
      await resize(t, const Size(1180, 820));
      for (final (k, v) in [('ui.columns', false), ('detail.cover', 'none')]) {
        app.settings
          ..set('ui.columns', true)
          ..set('detail.cover', 'side')
          ..set(k, v);
        await t.pumpAndSettle();
        expect(readWidth(t), greaterThan(600), reason: '$k $v');
      }
      app.settings.set('theme.textScale', 1.8);
      for (final size in const [Size(1180, 820), Size(820, 1180), Size(1366, 1024)]) {
        app.settings.set('detail.cover', 'side');
        await resize(t, size);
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
      expect(find.text('Blacklist'), findsOneWidget);
      await t.tap(find.text('Downloads'));
      await t.pumpAndSettle();
      expect(nav.current, 'downloads');
      await t.tap(find.byTooltip('Settings'));
      await t.pumpAndSettle();
      expect(nav.current, 'settings');
      // Portrait: still at the top, icons over labels so all of them fit.
      await resize(t, const Size(820, 1180));
      expect(find.byTooltip('Show sidebar'), findsOneWidget);
      expect(find.text('Blacklist'), findsOneWidget);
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
      expect(find.text('Gallery grid'), findsOneWidget);
      expect(find.text('Two columns on wide screens'), findsOneWidget); // Appearance is open
      await t.tap(find.text('Reader'));
      await t.pumpAndSettle();
      expect(find.text('Two pages side by side'), findsOneWidget);
      expect(find.text('Gallery grid'), findsOneWidget);
      // iPad portrait still has room; a narrower window doesn't: list, then page.
      await resize(t, const Size(820, 1180));
      expect(find.text('Gallery grid'), findsOneWidget);
      await resize(t, const Size(700, 1000));
      expect(find.text('Gallery grid'), findsNothing);
      expect(find.text('Two pages side by side'), findsOneWidget);
      app.settings.set('ui.columns', false);
      await resize(t, const Size(1180, 820));
      expect(find.text('Gallery grid'), findsNothing);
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
      expect(find.byTooltip('Search'), findsOneWidget);
      await t.tap(find.text('More'));
      await t.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      await t.tap(find.text('Blacklist'));
      await t.pumpAndSettle();
      expect(nav.current, 'blacklist');
      expect(find.text('More'), findsNothing); // the tab names where you are
      await t.tap(find.byTooltip('Search'));
      await t.pumpAndSettle();
      expect(nav.current, 'search');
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
    expect(barsShown.value, isFalse);
    section.pop();
    await t.pumpAndSettle();
    expect(barsShown.value, isTrue);
    await t.pumpWidget(const SizedBox());
  });

  for (final style in ['material', 'ios']) {
    testWidgets('$style: back from a scrolled gallery page shows the bar over a short history', (t) async {
      await start(t);
      app.settings
        ..set('ui.hideBars', true)
        ..set('ui.style', style)
        ..nav = ['history', 'home', 'search', 'settings'];
      final tags = [for (var i = 0; i < 60; i++) Tag.parse('tag:t$i')];
      for (var i = 0; i < 2; i++) {
        app.history.record(Gallery(source: 'none', id: '$i', title: 'Gallery $i', pages: 9, tags: tags), 0);
      }
      await t.pumpWidget(const ReaderApp());
      await t.pumpAndSettle();
      await t.tap(find.text('Gallery 0'));
      await t.pumpAndSettle();
      await t.drag(find.text('t5'), const Offset(0, -500));
      await t.pumpAndSettle();
      expect(barsShown.value, isFalse, reason: 'the gallery page hides the bar while scrolling down');
      await t.tap(find.byType(BackButton));
      await t.pumpAndSettle();
      expect(find.text('Gallery 1'), findsOneWidget);
      expect(barsShown.value, isTrue);
      final align = t.widget<AnimatedAlign>(find.descendant(of: find.byType(HidingBar), matching: find.byType(AnimatedAlign)));
      expect(align.heightFactor, 1);
      await t.pumpWidget(const SizedBox());
    });
  }
}

