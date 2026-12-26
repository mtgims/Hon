import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/chapter_filter.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/work.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/detail_screen.dart';
import 'package:hon/ui/gallery_card.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:hon/ui/library_top.dart';
import 'package:hon/ui/navigation.dart';
import 'package:hon/ui/reader_screen.dart';
import 'package:hon/ui/picked_series.dart';
import 'package:hon/ui/shell.dart';
import 'package:hon/ui/title_page.dart';
import 'package:material_ui/material_ui.dart';

import 'library_screen_test.dart' as l;
import 'touch_test.dart' show ChapterSource;

class _Plain extends ChapterSource {
  @override
  String get id => 'plain';
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async => g.isSeries && g.chapter.isEmpty ? l.series(g.id, g.title, chapters: 60) : g;
}

class _Empty extends ChapterSource {
  @override
  String get id => 'plain';
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async => l.series(g.id, g.title, chapters: 0);
}

void main() {
  /// A library of 30 titles, [n] series among them being read (Book [n] the last one).
  Future<void> open(WidgetTester t, {int n = 3, Size size = const Size(1400, 880), int chapters = 60}) async {
    await l.start(t, layout: 'desktop', size: size);
    app.sources['plain'] = _Plain();
    for (var i = 1; i <= n; i++) {
      final s = l.series('b$i', 'Book $i', chapters: chapters);
      app.shelf.add(s);
      app.history.record(s.chapterOf(s.chapters[1]), 2);
      app.history.lastIn(s.key)!.at = DateTime(2026, 1, i);
    }
    for (var i = 0; i < 30; i++) {
      app.shelf.add(l.single('x$i', 'Other $i'));
    }
    await t.pumpWidget(const ReaderApp());
    nav.go('library');
    await t.pumpAndSettle();
  }

  final reader = find.byType(ReaderLoading);
  final panel = find.byWidgetPredicate((w) => w is PickedSeries);

  /// The title beside the library.
  Finder shows(String name) => find.descendant(of: panel, matching: find.text(name));
  Finder card(String name) => find.byWidgetPredicate((w) => w is GalleryCard && w.gallery.title == name);
  Future<void> openPage(WidgetTester t) async {
    await t.tap(find.descendant(of: panel, matching: find.text('Details')));
    await t.pumpAndSettle();
  }

  ScrollPosition list(WidgetTester t) =>
      t.widget<CustomScrollView>(find.descendant(of: find.byType(GalleryGrid), matching: find.byType(CustomScrollView))).controller!.position;

  Future<TestGesture> mouse(WidgetTester t) async {
    final m = await t.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(m.removePointer);
    await m.addPointer(location: Offset.zero);
    return m;
  }

  testWidgets('the library has the book read last beside it, and only a click shows another', (t) async {
    await open(t);
    expect(shows('Book 3'), findsOneWidget);
    expect(shows('Continue: Chapter 2'), findsOneWidget);
    expect(shows('Chapter 2'), findsOneWidget, reason: 'its chapters, from where it goes on');
    expect(shows('Page 3 of 4'), findsOneWidget);
    final m = await mouse(t);
    await m.moveTo(t.getCenter(card('Other 29')));
    await t.pumpAndSettle(const Duration(seconds: 1));
    expect(shows('Book 3'), findsOneWidget, reason: 'pointing changes nothing');
    await t.tap(card('Other 29'), kind: PointerDeviceKind.mouse);
    await t.pumpAndSettle();
    expect(shows('Other 29'), findsOneWidget);
    expect(find.byType(DetailScreen), findsNothing);
    await openPage(t);
    expect(t.widget<DetailScreen>(find.byType(DetailScreen)).gallery.title, 'Other 29');
  });

  testWidgets('a double click reads on, two slow ones do not', (t) async {
    await open(t);
    Future<void> click() => t.tap(card('Other 28'), kind: PointerDeviceKind.mouse);
    await click();
    await t.pump(const Duration(seconds: 1));
    await click();
    await t.pump(const Duration(seconds: 1));
    expect(reader, findsNothing);
    await click();
    await t.pump(const Duration(milliseconds: 100));
    await click();
    await t.pump();
    expect(reader, findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the arrow keys go through the covers, showing each beside them', (t) async {
    await open(t);
    await t.tap(card('Other 29'));
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pumpAndSettle();
    expect(shows('Other 28'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pump();
    expect(reader, findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('as a list, a click on a column sorts by it, and covers come back as they were', (t) async {
    await open(t);
    await t.tap(find.byTooltip('Show as a list'));
    await t.pumpAndSettle();
    expect(t.getSize(card('Other 29')).height, lessThan(60));
    expect(shows('Book 3'), findsOneWidget);
    await t.tap(find.text('Title'));
    await t.pumpAndSettle();
    expect(app.shelf.all.sort, 'title');
    expect(t.getTopLeft(card('Book 1')).dy, lessThan(t.getTopLeft(card('Book 2')).dy));
    expect(t.getTopLeft(card('Book 3')).dy, lessThan(t.getTopLeft(card('Other 0')).dy));
    await t.tap(find.byTooltip('Show as covers'));
    await t.pumpAndSettle();
    expect(app.shelf.all.display, '');
  });

  testWidgets('searching the library filters it as you type and keeps the title beside it', (t) async {
    await open(t);
    await t.enterText(find.byType(TextField).hitTestable().last, 'Other 2');
    await t.pumpAndSettle();
    expect(card('Book 3'), findsNothing);
    expect(card('Other 29'), findsOneWidget);
    expect(shows('Book 3'), findsOneWidget);
  });

  for (final off in [false, true]) {
    testWidgets('a click opens the title ${off ? 'with that turned off' : 'in a narrow window'}', (t) async {
      await open(t, size: off ? const Size(1400, 880) : const Size(1000, 800));
      app.settings.set('lib.panel', off ? false : null);
      await t.pumpAndSettle();
      expect(panel, findsNothing);
      expect(find.byTooltip('Continue'), findsOneWidget, reason: 'the book read last, in a line');
      await t.tap(card('Other 29'));
      await t.pumpAndSettle();
      expect(find.byType(DetailScreen), findsOneWidget);
    });
  }

  testWidgets('Page Down, Page Up, End and Home scroll the page with nothing focused', (t) async {
    await open(t);
    final at = list(t);
    await t.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await t.pumpAndSettle();
    expect(at.pixels, closeTo(at.viewportDimension * .85, 1));
    await t.sendKeyEvent(LogicalKeyboardKey.end);
    await t.pumpAndSettle();
    expect(at.pixels, at.maxScrollExtent);
    await t.sendKeyEvent(LogicalKeyboardKey.pageUp);
    await t.pumpAndSettle();
    expect(at.pixels, lessThan(at.maxScrollExtent));
    await t.sendKeyEvent(LogicalKeyboardKey.home);
    await t.pumpAndSettle();
    expect(at.pixels, 0);
  });

  testWidgets('in a text field Home and End move the cursor, not the page', (t) async {
    await open(t);
    await t.enterText(find.byType(TextField).first, 'moon');
    await t.sendKeyEvent(LogicalKeyboardKey.end);
    await t.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await t.pumpAndSettle();
    expect(list(t).pixels, 0);
  });

  testWidgets('Escape leaves a title for the library, where it was', (t) async {
    await open(t);
    await t.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await t.pumpAndSettle();
    final at = list(t).pixels;
    await openPage(t);
    expect(find.byType(DetailScreen), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(find.byType(DetailScreen), findsNothing);
    expect(list(t).pixels, at);
  });

  testWidgets('a right click has the whole menu there at once, and Escape takes it away at once', (t) async {
    await open(t);
    app.settings.set('theme.animations', true);
    await t.pumpAndSettle();
    await t.tap(card('Other 29'), buttons: kSecondaryButton, kind: PointerDeviceKind.mouse);
    await t.pump();
    await t.pump();
    final item = find.widgetWithText(PopupMenuItem<MenuAct>, 'Remove from library');
    double seen() => t.widgetList<FadeTransition>(find.ancestor(of: item, matching: find.byType(FadeTransition))).fold(1, (o, f) => o * f.opacity.value);
    final menu = find.ancestor(of: item, matching: find.byType(IntrinsicWidth)).first;
    final size = t.getSize(menu);
    expect(seen(), 1);
    await t.pumpAndSettle();
    expect(t.getSize(menu), size);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pump();
    await t.pump();
    expect(item, findsNothing);
  });

  testWidgets('Escape clears the chapters selected on a page first, and only then leaves it', (t) async {
    await open(t);
    await openPage(t);
    await t.tap(find.text('Select all').hitTestable());
    await t.pumpAndSettle();
    expect(find.text('60 selected'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(find.text('60 selected'), findsNothing);
    expect(find.byType(DetailScreen), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(find.byType(DetailScreen), findsNothing);
  });

  testWidgets('Escape closes a menu and stays on the page', (t) async {
    await open(t);
    await openPage(t);
    await t.tap(find.byTooltip('More').hitTestable().first);
    await t.pumpAndSettle();
    expect(nav.popups.count.value, 1);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(nav.popups.count.value, 0);
    expect(find.byType(DetailScreen), findsOneWidget);
  });

  /// The sidebar's item with the focus.
  String? sideItem() => FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<SideItem>()?.label;

  testWidgets('Tab goes from the page to the sidebar and back, the sidebar one stop on the section shown', (t) async {
    await open(t);
    app.shelf.addCategory('Later');
    await t.pumpAndSettle();
    final stops = <String>[];
    for (var i = 0; i < 120 && stops.length < 2; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
      if (sideItem() case final s?) stops.add(s);
    }
    expect(stops, ['All', 'All'], reason: 'once each time round');
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.pump();
    expect(sideItem(), 'Later');
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pump();
    expect(sideItem(), isNull, reason: 'on to the page');
  });

  for (final shift in [false, true]) {
    testWidgets('${shift ? 'Shift+F10' : 'the menu key'} opens the focused cover\'s menu', (t) async {
      await open(t);
      while (FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<GalleryCard>() == null) {
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pump();
      }
      final title = FocusManager.instance.primaryFocus!.context!.findAncestorWidgetOfExactType<GalleryCard>()!.gallery.title;
      if (shift) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await t.sendKeyEvent(shift ? LogicalKeyboardKey.f10 : LogicalKeyboardKey.contextMenu);
      if (shift) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await t.pumpAndSettle();
      expect(nav.popups.count.value, 1);
      expect(find.text(title), findsWidgets);
      expect(find.text('Details'), findsNWidgets(2), reason: "the one beside the library and the menu's");
    });
  }

  testWidgets("a wide window has a title's chapters beside it from the top, a narrow one under it", (t) async {
    await open(t);
    await t.tap(find.widgetWithText(FilledButton, 'Details'));
    await t.pumpAndSettle();
    final chapter = find.text('Chapter 60');
    final title = find.descendant(of: find.byType(TitlePage), matching: find.text('Book 3'));
    expect(t.getRect(chapter).left, greaterThan(t.getRect(title).right));
    expect(t.getRect(chapter).top, lessThan(880 / 3));
    expect(find.text('Information'), findsOneWidget, reason: 'About is under the title, with no tab to pick');
    final before = t.getRect(title);
    await t.sendKeyEvent(LogicalKeyboardKey.end);
    await t.pumpAndSettle();
    expect(find.text('Chapter 1').hitTestable(), findsOneWidget);
    expect(t.getRect(title), before, reason: 'the title stays');
    t.view.physicalSize = const Size(940, 880) * t.view.devicePixelRatio;
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.home);
    await t.pumpAndSettle();
    expect(t.getRect(find.text('Chapter 60')).top, greaterThan(t.getRect(title.first).bottom));
    expect(t.takeException(), isNull);
  });

  testWidgets('the library\'s categories fold away in the sidebar, and show over the page instead', (t) async {
    await open(t);
    app.shelf.addCategory('Later');
    await t.pumpAndSettle();
    final later = find.widgetWithText(SideItem, 'Later');
    expect(later, findsOneWidget);
    expect(find.byType(CategoryLine), findsNothing);
    await t.tap(find.byTooltip('Collapse Library'));
    await t.pumpAndSettle();
    expect(later, findsNothing);
    expect(find.byType(CategoryLine), findsOneWidget);
    await t.tap(find.byTooltip('Expand Library'));
    await t.pumpAndSettle();
    expect(later, findsOneWidget);
  });

  testWidgets('the window opens as it was left, and keeps the size it goes back to while maximized', (t) async {
    await l.start(t, layout: 'desktop', size: const Size(1400, 880));
    const channel = MethodChannel('hon/window');
    final calls = <MethodCall>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (c) async {
      calls.add(c);
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
    Future<void> placed(int w, int h, bool maximized) => t.binding.defaultBinaryMessenger.handlePlatformMessage('hon/window',
        const StandardMethodCodec().encodeMethodCall(MethodCall('placed', {'width': w, 'height': h, 'maximized': maximized})), (_) {});

    AppWindow.remember(app.settings);
    expect(calls, isEmpty, reason: 'nothing to go back to yet');
    await placed(1200, 760, false);
    await placed(1920, 1080, true);
    AppWindow.remember(app.settings);
    expect(calls.single.method, 'place');
    expect(calls.single.arguments, {'width': 1200, 'height': 760, 'maximized': true});
  }, variant: const TargetPlatformVariant({TargetPlatform.linux, TargetPlatform.windows}));

  testWidgets("a title's page says in full that it has no chapters, or none past the filter", (t) async {
    await l.start(t, layout: 'desktop', size: const Size(1400, 880));
    app.sources['plain'] = _Empty();
    await t.pumpWidget(MaterialApp(home: DetailScreen(l.series('e', 'Empty', chapters: 0))));
    await t.pumpAndSettle();
    void whole(String text) {
      final line = t.renderObject<RenderParagraph>(find.descendant(of: find.text(text), matching: find.byType(RichText)));
      expect(line.size.height, greaterThanOrEqualTo(line.textSize.height), reason: text);
    }

    whole('No chapters yet');

    app.sources['plain'] = _Plain();
    final full = l.series('f', 'Full', chapters: 60);
    app.settings.setChapterFilter(full.key, app.settings.chapterFilterFor(full.key).copyWith(saved: 'saved'));
    await t.pumpWidget(MaterialApp(key: UniqueKey(), home: DetailScreen(full)));
    await t.pumpAndSettle();
    whole('No chapters match the filter');
    final button = t.getSize(find.widgetWithText(TextButton, 'Show all')).height;
    await t.pumpWidget(MaterialApp(home: Scaffold(body: Center(child: TextButton(onPressed: () {}, child: const Text('Show all'))))));
    expect(button, t.getSize(find.byType(TextButton)).height, reason: 'as tall as anywhere else');
    await t.pumpWidget(const SizedBox());
  });
}
