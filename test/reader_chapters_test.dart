import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/l10n.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/reading_mode.dart';
import 'package:hon/core/work.dart';
import 'package:hon/sources/source.dart';
import 'package:hon/ui/kit/kit.dart' show chordLabel;
import 'package:hon/ui/reader_chapters.dart';
import 'package:hon/ui/reader_screen.dart';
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

  Future<void> open(WidgetTester t, {int at = 30, int page = 0, Size size = const Size(1400, 860), String layout = 'desktop', String mode = 'ltr', bool beside = true}) async {
    await l.start(t, layout: layout, size: size);
    app.sources['plain'] = site = _Site();
    app.shelf.add(book);
    app.settings
      ..set('reader.chapters', beside)
      ..pickMode(chapter(at), mode, tall: false);
    addTearDown(() => t.pumpWidget(const SizedBox()));
    await t.pumpWidget(MaterialApp(home: ReaderScreen(chapter(at), start: page, chapters: app.readingOn.find, ending: app.readingOn.ending)));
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

  testWidgets('the button puts the chapters beside the page, which makes room, and takes them away', (t) async {
    await open(t, beside: false);
    expect(panel, findsNothing);
    await bars(t);
    await t.tap(find.byTooltip('Chapters'));
    await settle(t);
    expect(row(30), findsOneWidget, reason: 'from the one being read');
    expect(t.getRect(panel).right, t.getRect(find.byType(PageView)).left);
    expect(t.getRect(find.byType(PageView)).right, 1400);
    expect(app.settings.b('reader.chapters'), isTrue);
    await t.tap(find.byTooltip('Chapters'));
    await settle(t);
    expect(panel, findsNothing);
    expect(t.getRect(find.byType(PageView)).left, 0);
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
    await open(t, layout: 'touch', size: const Size(390, 844));
    expect(panel, findsNothing);
    await t.pumpWidget(const SizedBox());
    await open(t, size: const Size(700, 800));
    expect(panel, findsNothing);
    await t.pumpWidget(MaterialApp(key: UniqueKey(), home: ReaderScreen(l.single('x', 'One')..pages = 4)));
    await settle(t);
    expect(find.byType(ReaderScreen), findsOneWidget);
    expect(panel, findsNothing);
    await bars(t);
    expect(find.byTooltip('Chapters'), findsNothing);
  });
}
