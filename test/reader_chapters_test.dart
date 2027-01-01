import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/l10n.dart';
import 'package:hon/core/library.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/reading_mode.dart';
import 'package:hon/core/work.dart';
import 'package:hon/sources/source.dart';
import 'package:hon/ui/kit/kit.dart' show SidePanel, chordLabel;
import 'package:hon/ui/reader_chapters.dart';
import 'package:hon/ui/reader_page.dart' show ReaderPageImage;
import 'package:hon/ui/reader_screen.dart';
import 'package:hon/ui/widgets.dart' show AppImage, BoxImage, fileSizes;
import 'package:material_ui/material_ui.dart';

import 'library_screen_test.dart' as l;
import 'touch_test.dart' show ChapterSource;

class _Site extends ChapterSource {
  final asked = <String>[];
  final waits = <String, Completer<void>>{};
  Object? fails;
  @override
  String get id => 'plain';
  @override
  String? codeId;
  @override
  Future<Gallery> chapter(Gallery series, String id, {Stop? stop}) async {
    asked.add(id);
    await waits[id]?.future;
    if (fails case final e?) throw e;
    return series.chapterOf(series.chapters.firstWhere((c) => c.id == id))..pages = 4;
  }
}

void main() {
  late _Site site;
  final book = l.series('b', 'Book', chapters: 60);
  Gallery chapter(int n) => book.chapterOf(book.chapters[n - 1])..pages = 4;
  final panel = find.byType(ReaderChapters);
  Finder row(int n) => find.descendant(of: panel, matching: find.text('Chapter $n'));

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 12; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> open(WidgetTester t, {int at = 30, int page = 0, Size size = const Size(1400, 860), String layout = 'desktop', String mode = 'ltr', bool beside = true, int pages = 4, bool come = true}) async {
    await l.start(t, layout: layout, size: size);
    app.sources['plain'] = site = _Site();
    app.shelf.add(book);
    fileSizes.clear();
    // Pages that have come, so what's opened is read.
    for (var n = 1; come && n <= 60; n++) {
      for (var i = 0; i < pages; i++) {
        fileSizes[AppImage(ImageCacheDisk.pageKey(chapter(n), i), (_) async => Uri())] = const Size(1000, 1400);
      }
    }
    app.settings
      ..set('reader.chaptersOpen', beside)
      ..pickMode(chapter(at), mode, tall: false);
    addTearDown(() => t.pumpWidget(const SizedBox()));
    await t.pumpWidget(MaterialApp(home: ReaderScreen(chapter(at)..pages = pages, start: page, chapters: app.readingOn.find, ending: app.readingOn.ending)));
    await settle(t);
  }

  Gallery reading(WidgetTester t) => t.widget<ReaderChapters>(panel).chapter;

  /// The page area's controls are up while the mouse is at its top.
  Future<void> bars(WidgetTester t) async {
    final m = await t.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(m.removePointer);
    final x = t.view.physicalSize.width / t.view.devicePixelRatio / 2;
    await m.addPointer(location: Offset(x, 400));
    await m.moveTo(Offset(x, 5));
    await settle(t);
  }

  final button = find.byTooltip('Chapters'), page = find.byType(PageView);
  Rect strip(WidgetTester t) => t.getRect(find.byType(ReaderPageImage).first);

  for (final mode in ['ltr', 'webtoon']) {
    testWidgets('the chapters open over the page, which stays as it is, under a button that stays put ($mode)', (t) async {
      await open(t, beside: false, mode: mode);
      if (mode == 'webtoon') {
        await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await t.sendKeyEvent(LogicalKeyboardKey.minus);
        await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await settle(t);
      }
      final was = strip(t);
      await bars(t);
      final at = t.getRect(button);
      await t.tap(button);
      await settle(t);
      expect(row(30), findsOneWidget, reason: 'from the one being read');
      expect(strip(t), was);
      expect(t.getRect(button), at);
      expect(t.getRect(panel).top, greaterThanOrEqualTo(at.bottom));
      await t.tap(button);
      await settle(t);
      expect(panel, findsNothing);
      expect(strip(t), was);
    });
  }

  testWidgets("an extension updated while its chapter is read leaves the pages there; opened again, they're asked of the new code", (t) async {
    String? shown() => switch (t.widget<ReaderPageImage>(find.byType(ReaderPageImage).first).provider) {
          BoxImage(image: final AppImage page) => page.by,
          final other => throw StateError('$other'),
        };
    await open(t, beside: false);
    expect(shown(), isNull);
    await t.pumpWidget(const SizedBox());
    site.codeId = 'old';
    final reader = MaterialApp(home: ReaderScreen(chapter(30), chapters: app.readingOn.find, ending: app.readingOn.ending));
    await t.pumpWidget(reader);
    await settle(t);
    expect(shown(), 'old');
    site.codeId = 'new';
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await settle(t);
    expect(shown(), 'old');
    await t.pumpWidget(const SizedBox());
    await t.pumpWidget(reader);
    await settle(t);
    expect(shown(), 'new');
  });

  testWidgets('a click on the page or Escape closes the list, and neither turns the page or leaves', (t) async {
    await open(t, beside: false, page: 2);
    for (final close in [
      () => t.tapAt(const Offset(1300, 430)),
      () => t.sendKeyEvent(LogicalKeyboardKey.escape),
    ]) {
      await t.sendKeyEvent(LogicalKeyboardKey.keyM);
      await settle(t);
      await t.tap(button);
      await settle(t);
      expect(panel, findsOneWidget);
      await close();
      await settle(t);
      expect(panel, findsNothing);
      expect(find.bySemanticsLabel('Page 3 of 4'), findsOneWidget);
      if (button.evaluate().isNotEmpty) await t.sendKeyEvent(LogicalKeyboardKey.keyM);
      await settle(t);
    }
  });

  testWidgets('a chapter still on its way when the page is clicked is not shown', (t) async {
    await open(t, beside: false);
    await t.sendKeyEvent(LogicalKeyboardKey.keyM);
    await settle(t);
    await t.tap(button);
    await settle(t);
    site.waits['31'] = Completer();
    await t.tap(row(31));
    await settle(t);
    await t.tapAt(const Offset(1300, 430));
    await settle(t);
    site.waits['31']!.complete();
    await settle(t);
    expect(app.history.of(chapter(31)), isNull);
  });

  testWidgets('a chapter picked over the page closes the list; the wheel over it leaves the page', (t) async {
    await open(t, beside: false, page: 2);
    await t.sendKeyEvent(LogicalKeyboardKey.keyM);
    await settle(t);
    await t.tap(button);
    await settle(t);
    final wheel = TestPointer(7, PointerDeviceKind.mouse)..hover(t.getCenter(panel));
    await t.sendEventToBinding(wheel.scroll(const Offset(0, 60)));
    await settle(t);
    expect(find.bySemanticsLabel('Page 3 of 4'), findsOneWidget);
    await t.tap(row(31));
    await settle(t);
    expect(panel, findsNothing);
    expect(app.history.of(chapter(31))?.page, 0);
  });

  testWidgets('kept open, the chapters go beside the page, and the button and the way back stay put', (t) async {
    await open(t, beside: false);
    await t.sendKeyEvent(LogicalKeyboardKey.keyM);
    await settle(t);
    final at = t.getRect(button), back = t.getRect(find.byType(BackButton));
    await t.tap(button);
    await settle(t);
    await t.tap(find.byTooltip('Keep the chapter list open'));
    await settle(t);
    expect(app.settings.b('reader.chaptersOpen'), isTrue);
    expect(t.getRect(panel).right, t.getRect(page).left);
    expect(t.getRect(page).right, 1400);
    expect(t.getRect(button), at);
    expect(t.getRect(find.byType(BackButton)), back);
    await t.tapAt(const Offset(850, 430));
    await settle(t);
    expect(panel, findsOneWidget, reason: 'a click on the page leaves it');
    await t.tap(find.byTooltip('Keep the chapter list open'));
    await settle(t);
    expect(t.getRect(page).left, 0);
    expect(panel, findsOneWidget, reason: 'over the page again');
  });

  testWidgets('a strip with room beside it stays as wide with the chapters kept open', (t) async {
    await open(t, beside: false, mode: 'webtoon');
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    for (var i = 0; i < 3; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.minus);
      await settle(t);
    }
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(t);
    final was = strip(t).width;
    expect(was, lessThan(1000));
    app.settings.set('reader.chaptersOpen', true);
    await settle(t);
    expect(strip(t).width, closeTo(was, .5));
    app.settings.set('reader.chaptersOpen', false);
    await settle(t);
    expect(strip(t).width, closeTo(was, .5));
  });

  testWidgets('the settings open over the page too, in place of the chapters', (t) async {
    await open(t, beside: false, mode: 'webtoon');
    await t.sendKeyEvent(LogicalKeyboardKey.keyM);
    await settle(t);
    final was = strip(t);
    await t.tap(button);
    await settle(t);
    await t.tap(find.byTooltip('Reader settings'));
    await settle(t);
    expect(find.byType(SidePanel), findsOneWidget);
    expect(panel, findsNothing);
    expect(strip(t), was);
    await t.tapAt(const Offset(500, 430));
    await settle(t);
    expect(find.byType(SidePanel), findsNothing);
  });

  for (final mode in ['ltr', 'webtoon']) {
    testWidgets('a click reads another chapter in the same reader, leaving those between unread ($mode)', (t) async {
      await open(t, mode: mode, page: 3);
      final reader = t.state(find.byType(ReaderScreen));
      await t.tap(row(33));
      await settle(t);
      expect(reading(t).chapter, '33');
      expect(t.state(find.byType(ReaderScreen)), same(reader));
      expect(app.history.of(chapter(33))?.page, 0);
      expect(app.history.finished(chapter(31)), isFalse);
      expect(app.history.finished(chapter(32)), isFalse);
      await t.sendKeyEvent(LogicalKeyboardKey.end);
      await settle(t);
      expect(find.bySemanticsLabel('Page 4 of 4'), findsOneWidget, reason: 'the keys still turn its pages');
    });
  }

  testWidgets('a chapter left halfway opens there', (t) async {
    await open(t);
    app.history.record(chapter(28), 2);
    await settle(t);
    await t.tap(row(28));
    await settle(t);
    expect(app.history.of(chapter(28))?.page, 2);
    expect(find.bySemanticsLabel('Page 3 of 4'), findsOneWidget);
  });

  testWidgets('the last one clicked is read, whichever comes first', (t) async {
    await open(t);
    site.waits['28'] = Completer();
    await t.tap(row(28));
    await settle(t);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(reading(t).chapter, '30', reason: 'the page stays until the other is here');
    await t.tap(row(33));
    await settle(t);
    expect(reading(t).chapter, '33');
    site.waits['28']!.complete();
    await settle(t);
    expect(reading(t).chapter, '33');
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('one that cannot be read says so beside the page, which stays, and Retry reads it', (t) async {
    await open(t);
    site.fails = SourceException('Site is down', source: 'plain');
    await t.tap(row(28));
    await settle(t);
    expect(find.descendant(of: panel, matching: find.textContaining('Site is down')), findsOneWidget);
    expect(reading(t).chapter, '30');
    site.fails = null;
    await t.tap(find.text('Retry'));
    await settle(t);
    expect(reading(t).chapter, '28');
    expect(find.textContaining('Site is down'), findsNothing);
  });

  testWidgets('reading on moves the mark, and brings its row into view', (t) async {
    await open(t);
    final list = t.state<ScrollableState>(find.descendant(of: panel, matching: find.byType(Scrollable)).first).position;
    list.jumpTo(0);
    await settle(t);
    expect(row(31), findsNothing);
    for (var i = 0; i < 4; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await settle(t);
    }
    expect(reading(t).chapter, '31');
    expect(row(31).hitTestable(), findsOneWidget);
  });

  testWidgets('a click near the page\'s left edge turns back, beside the chapters too', (t) async {
    await open(t, page: 2);
    await t.tapAt(const Offset(ReaderChapters.width + 60, 430));
    await settle(t);
    expect(app.history.of(chapter(30))?.page, 1);
  });

  final list = find.byType(ReaderChapterList);
  Finder over(int n) => find.descendant(of: list, matching: find.text('Chapter $n'));

  for (final (name, layout, style, size) in [
    ('a phone', 'touch', 'material', const Size(390, 844)),
    ('an iPhone', 'touch', 'ios', const Size(390, 844)),
    ('a tablet', 'touch', 'material', const Size(1180, 820)),
    ('a narrow window', 'desktop', 'material', const Size(640, 800)),
  ]) {
    Future<void> pick(WidgetTester t) async {
      if (layout == 'desktop') {
        await bars(t);
      } else {
        await t.tapAt(Offset(size.width / 2, size.height / 2));
        await settle(t);
      }
      await t.tap(find.byTooltip('Chapters').hitTestable());
      await settle(t);
    }

    testWidgets('on $name the button lists the chapters over the page, and one picked is read, those between left unread', (t) async {
      await open(t, layout: layout, size: size);
      app.settings.set('theme.style', style);
      await settle(t);
      await pick(t);
      expect(over(30), findsOneWidget);
      await t.tap(over(33));
      await settle(t);
      expect(list, findsNothing);
      expect(app.history.of(chapter(33))?.page, 0);
      expect(app.history.finished(chapter(31)), isFalse);
      expect(app.history.finished(chapter(32)), isFalse);
    });

    testWidgets('on $name a chapter that cannot be read says so in the list, and Retry reads it', (t) async {
      await open(t, layout: layout, size: size);
      app.settings.set('theme.style', style);
      await settle(t);
      await pick(t);
      site.fails = SourceException('Site is down', source: 'plain');
      await t.tap(over(31));
      await settle(t);
      expect(find.descendant(of: list, matching: find.textContaining('Site is down')), findsOneWidget);
      site.fails = null;
      await t.tap(find.text('Retry'));
      await settle(t);
      expect(list, findsNothing);
      expect(app.history.of(chapter(31))?.page, 0);
    });
  }

  testWidgets('rows are tall enough for a finger, and the list opens on the chapter being read', (t) async {
    await open(t, layout: 'touch', size: const Size(390, 844), at: 50);
    await t.tapAt(const Offset(195, 422));
    await settle(t);
    await t.tap(find.byTooltip('Chapters').hitTestable());
    await settle(t);
    expect(over(50).hitTestable(), findsOneWidget);
    expect(t.getTopLeft(over(50)).dy - t.getTopLeft(over(51)).dy, anyOf(48, -48));
  });

  testWidgets('a list whose chapter shows at its top opens there', (t) async {
    await open(t, layout: 'touch', size: const Size(390, 844), at: 55);
    await t.tapAt(const Offset(195, 422));
    await settle(t);
    await t.tap(find.byTooltip('Chapters').hitTestable());
    await settle(t);
    expect(over(55).hitTestable(), findsOneWidget);
    expect(t.state<ScrollableState>(find.descendant(of: list, matching: find.byType(Scrollable)).first).position.pixels, 0);
  });

  testWidgets('on a phone the list leaves the page in sight, a pull makes it taller, and one down closes it', (t) async {
    await open(t, layout: 'touch', size: const Size(390, 844), at: 20);
    Future<void> show() async {
      await t.tapAt(const Offset(195, 422));
      await settle(t);
      await t.tap(find.byTooltip('Chapters').hitTestable());
      await settle(t);
    }

    await show();
    final handle = find.bySemanticsLabel(RegExp('^Make (taller|shorter)'));
    double top() => t.getRect(handle).top;
    expect(top(), closeTo(844 * .4, 1));
    expect(over(20).hitTestable(), findsOneWidget);
    await t.drag(handle, const Offset(0, -200));
    await settle(t);
    expect(top(), lessThan(80));
    await t.tap(handle);
    await settle(t);
    expect(top(), closeTo(844 * .4, 1), reason: 'without a pull too');
    await t.drag(handle, const Offset(0, 300));
    await settle(t);
    expect(list, findsNothing);
    await t.tapAt(const Offset(195, 422));
    await settle(t);
    await show();
    await t.drag(find.descendant(of: list, matching: find.text('Book')), const Offset(0, -200));
    await settle(t);
    expect(top(), lessThan(80), reason: 'by the name above the list too');
    await t.tapAt(const Offset(195, 10));
    await settle(t);
    expect(list, findsNothing);
  });

  testWidgets('on a phone held sideways the list is at its side, the height of the screen', (t) async {
    await open(t, layout: 'touch', size: const Size(844, 390));
    await t.tapAt(const Offset(422, 195));
    await settle(t);
    await t.tap(find.byTooltip('Chapters').hitTestable());
    await settle(t);
    expect(t.getRect(list).left, greaterThan(422));
    expect(t.getRect(list).height, greaterThan(360));
    expect(over(30).hitTestable(), findsOneWidget);
  });

  testWidgets('a chapter still on its way when the list is closed is not shown', (t) async {
    await open(t, layout: 'touch', size: const Size(390, 844));
    await t.tapAt(const Offset(195, 422));
    await settle(t);
    await t.tap(find.byTooltip('Chapters').hitTestable());
    await settle(t);
    site.waits['31'] = Completer();
    await t.tap(over(31));
    await settle(t);
    Navigator.of(t.element(list), rootNavigator: true).pop();
    await settle(t);
    site.waits['31']!.complete();
    await settle(t);
    expect(app.history.of(chapter(31)), isNull);
  });

  testWidgets('N and Shift+N go to the next and the previous chapter, leaving this one unread', (t) async {
    await open(t);
    await t.sendKeyEvent(LogicalKeyboardKey.keyN);
    await settle(t);
    expect(reading(t).chapter, '31');
    expect(app.history.finished(chapter(30)), isFalse);
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyN);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await settle(t);
    expect(reading(t).chapter, '30');
  });

  final next = find.byTooltip(RegExp('^Next page')), prev = find.byTooltip(RegExp('^Previous page'));
  Finder at(int page, int of) => find.bySemanticsLabel('Page $page of $of');

  Future<void> holding(WidgetTester t, LogicalKeyboardKey k, Future<void> Function() what) async {
    await t.sendKeyDownEvent(k);
    await what();
    await t.sendKeyUpEvent(k);
    await settle(t);
  }

  for (final mode in ['ltr', 'webtoon']) {
    testWidgets('Shift skips ten pages, with the buttons and the arrows, and stops at the chapter\'s ends first ($mode)', (t) async {
      await open(t, beside: false, mode: mode, pages: 24);
      await t.sendKeyEvent(LogicalKeyboardKey.keyM);
      await settle(t);
      await holding(t, LogicalKeyboardKey.shiftLeft, () => t.tap(next));
      expect(at(11, 24), findsOneWidget);
      expect(find.byTooltip('Back to page 1'), findsOneWidget);
      await holding(t, LogicalKeyboardKey.shiftLeft, () => t.sendKeyEvent(LogicalKeyboardKey.arrowRight));
      expect(at(21, 24), findsOneWidget);
      await holding(t, LogicalKeyboardKey.shiftLeft, () => t.tap(next));
      expect(at(24, 24), findsOneWidget);
      await holding(t, LogicalKeyboardKey.shiftLeft, () => t.tap(prev));
      expect(at(14, 24), findsOneWidget);
      app.settings.set('reader.skip', 3);
      await holding(t, LogicalKeyboardKey.shiftLeft, () => t.sendKeyEvent(LogicalKeyboardKey.arrowLeft));
      expect(at(11, 24), findsOneWidget);
      expect(app.history.finished(chapter(30)), isFalse);
    });
  }

  testWidgets('Ctrl goes a whole chapter, with the buttons and the arrows; one read opens at its start', (t) async {
    await open(t, beside: false, page: 2);
    app.history.record(chapter(29), 3);
    await t.sendKeyEvent(LogicalKeyboardKey.keyM);
    await settle(t);
    expect(app.history.finished(chapter(29)), isTrue);
    await holding(t, LogicalKeyboardKey.controlLeft, () => t.tap(prev));
    expect(find.text('Book · Chapter 29'), findsOneWidget);
    expect(at(1, 4), findsOneWidget);
    await holding(t, LogicalKeyboardKey.controlLeft, () => t.sendKeyEvent(LogicalKeyboardKey.arrowRight));
    expect(find.text('Book · Chapter 30'), findsOneWidget);
    expect(at(3, 4), findsOneWidget, reason: 'where it was left');
    await t.tap(find.byTooltip('Next chapter'));
    await settle(t);
    expect(find.text('Book · Chapter 31'), findsOneWidget);
    await t.tap(find.byTooltip('Previous chapter'));
    await settle(t);
    expect(find.text('Book · Chapter 30'), findsOneWidget);
  });

  testWidgets('right to left, the buttons and arrows at the left go on', (t) async {
    await open(t, beside: false, mode: 'rtl', pages: 24);
    await t.sendKeyEvent(LogicalKeyboardKey.keyM);
    await settle(t);
    final order = [find.byTooltip('Next chapter'), next, prev, find.byTooltip('Previous chapter')];
    for (var i = 1; i < order.length; i++) {
      expect(t.getCenter(order[i - 1]).dx, lessThan(t.getCenter(order[i]).dx));
    }
    await holding(t, LogicalKeyboardKey.shiftLeft, () => t.sendKeyEvent(LogicalKeyboardKey.arrowLeft));
    expect(at(11, 24), findsOneWidget);
    await holding(t, LogicalKeyboardKey.controlLeft, () => t.sendKeyEvent(LogicalKeyboardKey.arrowLeft));
    expect(find.text('Book · Chapter 31'), findsOneWidget);
  });

  testWidgets('held down, the button turns page after page until it is let go, and stops at the chapter\'s end', (t) async {
    await open(t, beside: false, pages: 12);
    await t.sendKeyEvent(LogicalKeyboardKey.keyM);
    await settle(t);
    final was = t.getRect(next);
    int now() => [for (var i = 1; i <= 12; i++) if (at(i, 12).evaluate().isNotEmpty) i].single;
    Future<void> hold(int ticks) async {
      final m = await t.startGesture(t.getCenter(next), kind: PointerDeviceKind.mouse);
      for (var i = 0; i < ticks; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await t.pump(const Duration(milliseconds: 60));
      }
      await m.up();
      await settle(t);
    }

    await hold(25);
    final after = now();
    expect(after, greaterThan(2));
    expect(after, lessThan(12));
    await settle(t);
    expect(now(), after, reason: 'let go');
    await hold(120);
    expect(now(), 12);
    expect(find.text('Book · Chapter 30'), findsOneWidget);
    expect(t.getRect(next), was, reason: 'the button stays under the pointer');
  });

  testWidgets('on a phone buttons beside the slider go to the chapters around', (t) async {
    await open(t, layout: 'touch', size: const Size(320, 640), pages: 24);
    await t.tapAt(const Offset(160, 320));
    await settle(t);
    await t.tap(find.byTooltip('Next chapter'));
    await settle(t);
    expect(app.history.of(chapter(31))?.page, 0);
    await t.tap(find.byTooltip('Previous chapter'));
    await settle(t);
    expect(find.text('Book · Chapter 30'), findsOneWidget);
  });

  testWidgets('in Spanish the space bar and keys with Shift do what they do in English', (t) async {
    await open(t);
    setLanguage('es-419');
    addTearDown(() => setLanguage('en'));
    await t.sendKeyEvent(LogicalKeyboardKey.space);
    await settle(t);
    expect(find.bySemanticsLabel('Página 2 de 4'), findsOneWidget);
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyN);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await settle(t);
    expect(reading(t).chapter, '29');
    expect([for (final k in ['Shift+N', 'Ctrl++', 'Ctrl+Shift+B', 'Space', 'F5']) chordLabel(k)], ['Mayús+N', 'Ctrl++', 'Ctrl+Mayús+B', 'Espacio', 'F5']);
  });

  testWidgets('past the last chapter the key says there is none', (t) async {
    await open(t, at: 60);
    await t.sendKeyEvent(LogicalKeyboardKey.keyN);
    await settle(t);
    expect(reading(t).chapter, '60');
    expect(find.text('No next chapter'), findsOneWidget);
  });

  testWidgets('no chapters beside a page on a phone, in a narrow window, or for a single book', (t) async {
    await open(t, layout: 'touch', size: const Size(390, 844), come: false);
    expect(panel, findsNothing);
    await t.pumpWidget(const SizedBox());
    await open(t, size: const Size(700, 800), come: false);
    expect(panel, findsNothing);
    await t.pumpWidget(MaterialApp(key: UniqueKey(), home: ReaderScreen(l.single('x', 'One')..pages = 4)));
    await settle(t);
    expect(find.byType(ReaderScreen), findsOneWidget);
    expect(panel, findsNothing);
    await bars(t);
    expect(find.byTooltip('Chapters'), findsNothing);
  });

  testWidgets('closed after a chapter Hon kept ready was read, it says the chapter is gone, and Undo brings it back', (t) async {
    await l.start(t);
    app.sources['plain'] = site = _Site();
    app.shelf.add(book);
    app.settings.set('dl.ahead', '1');
    app.downloads.setPaused(true);
    await t.runAsync(() => app.readAhead.fetch(chapter(29)));
    expect([for (final d in app.downloads.tasks) d.gallery.key], [chapter(30).key]);
    final saved = LibraryItem(chapter(30), '${app.root}/30', DateTime(2026));
    app.library.items = [LibraryItem(book, app.root, DateTime(2026), chapters: [saved])];
    app.library.byKey[chapter(30).key] = saved;
    fileSizes[AppImage(ImageCacheDisk.pageKey(chapter(30), 3), (_) async => Uri())] = const Size(1000, 1400);

    await t.pumpWidget(const MaterialApp(home: Scaffold()));
    unawaited(t.state<NavigatorState>(find.byType(Navigator)).push(MaterialPageRoute<void>(builder: (_) => ReaderScreen(chapter(30), start: 3))));
    await settle(t);
    expect(find.byType(ReaderScreen), findsOneWidget);
    t.state<NavigatorState>(find.byType(Navigator)).pop();
    await settle(t);
    expect(find.text('Deleted 1 read chapter'), findsOneWidget);
    expect(app.library.byKey[chapter(30).key], isNull);
    await t.tap(find.text('Undo'));
    await settle(t);
    expect(app.library.byKey[chapter(30).key], saved);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 20));
  });
}
