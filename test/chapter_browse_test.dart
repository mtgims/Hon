// Going through a long list of chapters.
import 'package:flutter/gestures.dart' show PointerDeviceKind, kMiddleMouseButton, kPrimaryButton, kSecondaryButton;
import 'package:flutter/semantics.dart' show SemanticsAction;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/work.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/chapter_browse.dart';
import 'package:hon/ui/detail_screen.dart';
import 'package:hon/ui/kit/kit.dart';
import 'package:hon/ui/navigation.dart';
import 'package:hon/ui/reader_chapters.dart';
import 'package:material_ui/material_ui.dart';

import 'favorites_test.dart' show start;
import 'short_pages_test.dart' show mainList;
import 'touch_test.dart' show ChapterSource;

/// Every seventh name takes two lines, so rows aren't all as tall.
Gallery long(int n) => Gallery(source: 'ch', id: 'long$n', title: 'Long', kind: 'series', chapters: [
      for (var i = 1; i <= n; i++)
        Chapter(id: 'c$i', title: i % 7 == 0 ? List.filled(12, 'wordy').join(' ') : '', number: i.toDouble(), pages: 4),
    ]);

class _Source extends ChapterSource {
  _Source(this.series);
  final Gallery series;
  @override
  Future<Gallery> detail(Gallery g, {Stop? stop}) async => series;
}

/// Chapter [n]'s row, or the one before's when it's called something else.
Finder row(int n) => n % 7 == 0 ? row(n - 1) : find.textContaining(RegExp('^Chapter $n(\\D|\$)'));

/// Rows built while [run] goes.
Future<int> built(Future<void> Function() run) async {
  var n = 0;
  debugOnRebuildDirtyWidget = (e, _) => '${e.widget.runtimeType}' == '_ChapterRow' ? n++ : null;
  try {
    await run();
  } finally {
    debugOnRebuildDirtyWidget = null;
  }
  return n;
}

/// The handle at the list's edge.
Finder handle() => find.byWidgetPredicate((w) => w is Semantics && w.properties.label == 'Go to a chapter');
String at(WidgetTester t) => t.widget<Semantics>(handle()).properties.value!;

/// Continue.
Finder button() => find.byType(TurnsChapters);
String says(WidgetTester t) => t.widget<RichText>(find.descendant(of: find.descendant(of: button(), matching: find.byType(TurnedLabel)), matching: find.byType(RichText))).text.toPlainText();

/// Goes by a key, once a click on the handle gave it the focus.
Future<void> key(WidgetTester t, LogicalKeyboardKey k) async {
  await t.tapAt(t.getCenter(handle()), kind: PointerDeviceKind.mouse);
  await t.sendKeyEvent(k);
  await t.pumpAndSettle();
}

ScrollPosition pageOf(WidgetTester t) => Scrollable.of(t.element(find.byType(BrowseRows, skipOffstage: false)), axis: Axis.vertical).position;

Future<void> turn(WidgetTester t, TestGesture g, Offset by, {int steps = 20}) async {
  for (var i = 0; i < steps; i++) {
    await g.moveBy(by / steps.toDouble());
    await t.pump(const Duration(milliseconds: 8));
  }
}

void main() {
  Future<void> title(WidgetTester t, {String layout = 'touch', Size size = const Size(390, 844), String style = 'material', String scrollbars = 'off', bool hint = false}) async {
    await start(t, layout: layout, size: size, style: style);
    if (!hint) app.settings.browseHints = 3;
    app.settings.set('theme.scrollbars', scrollbars);
    final s = long(1050);
    app.sources['ch'] = _Source(s);
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    nav.keys['library']!.currentState!.push(MaterialPageRoute<void>(builder: (_) => DetailScreen(s)));
    await t.pumpAndSettle();
  }

  for (final style in ['material', 'ios']) {
    testWidgets("Continue turns through the title's chapters, and says which one it's at ($style)", (t) async {
      await title(t, style: style);
      for (var i = 0; nav.bars.hidden < 1 && i < 10; i++) {
        await t.drag(find.byType(DetailScreen), const Offset(0, -300));
        await t.pumpAndSettle();
      }
      expect(nav.bars.hidden, 1);
      final own = says(t), before = t.getCenter(button());

      final g = await t.startGesture(before);
      await turn(t, g, const Offset(12, 0), steps: 2);
      // To the right is towards the first, and only the rows there are built.
      final n = await built(() => turn(t, g, const Offset(130, 0), steps: 1));
      expect(n, lessThan(60));
      final far = int.parse(RegExp(r'^Chapter (\d+)$').firstMatch(says(t))!.group(1)!);
      expect(far, inInclusiveRange(450, 700));
      expect(find.descendant(of: find.byType(BrowseRows), matching: row(far)).hitTestable(), findsOneWidget);

      // At the end of the list nothing moves under the finger.
      for (var i = 0; i < 30; i++) {
        await turn(t, g, const Offset(12, 0), steps: 1);
        expect(t.getCenter(button()), before);
      }
      expect(says(t), 'Chapter 1');
      await g.up();
      await t.pumpAndSettle();
      expect(says(t), own);
      expect(row(1).hitTestable(), findsOneWidget);
      expect(find.byType(DetailScreen), findsOneWidget, reason: "it wasn't tapped");
      expect(nav.bars.hidden, 0, reason: 'the end of the list brings the bar back');
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  for (final (how, buttons) in const [('holding', kPrimaryButton), ('right-clicking', kSecondaryButton)]) {
    testWidgets("$how Continue asks for a chapter's number", (t) async {
      await title(t);
      await t.drag(find.byType(DetailScreen), const Offset(0, -900));
      await t.pumpAndSettle();
      Future<void> ask(String number) async {
        buttons == kPrimaryButton ? await t.longPress(button()) : await t.tap(button(), buttons: buttons);
        await t.pumpAndSettle();
        await t.enterText(find.byType(TextField).last, number);
        await t.tap(find.widgetWithText(FilledButton, 'Go'));
        await t.pumpAndSettle();
      }

      await ask('500');
      expect(row(500).hitTestable(), findsOneWidget);
      // Past the last is the last, and something else nowhere.
      await ask('9999');
      expect(row(1050).hitTestable(), findsOneWidget);
      await ask('x');
      expect(row(1050).hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('above the chapters Continue is only a button', (t) async {
    await title(t, size: const Size(390, 560));
    await t.drag(button(), const Offset(150, 0));
    await t.pumpAndSettle();
    expect(mainList(t)!.pixels, 0);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets("Continue says how it's dragged, until it was or three times", (t) async {
    await title(t, size: const Size(390, 560), hint: true);
    Finder hint() => find.text('Drag to browse chapters');
    expect(hint(), findsNothing);
    await t.drag(find.byType(DetailScreen), const Offset(0, -900));
    await t.pumpAndSettle();
    expect(hint().hitTestable(), findsOneWidget);
    // The marks along the button make room for it.
    double marks() => t.widget<AnimatedOpacity>(find.descendant(of: button(), matching: find.byType(AnimatedOpacity))).opacity;
    expect(marks(), 0);
    await t.pump(const Duration(milliseconds: 4100));
    await t.pumpAndSettle();
    expect(hint(), findsNothing);
    expect(marks(), 1);
    expect(app.settings.browseHints, 1);
    await t.drag(find.byType(DetailScreen), const Offset(0, -300));
    await t.pumpAndSettle();
    expect(hint(), findsNothing, reason: 'once a visit');
    await t.drag(button(), const Offset(60, 0));
    await t.pumpAndSettle();
    expect(app.settings.browseHints, 3);
    await t.pumpWidget(const SizedBox());
  });

  for (final (layout, size) in const [('touch', Size(844, 390)), ('desktop', Size(1400, 860)), ('desktop', Size(640, 700))]) {
    testWidgets("where the title's page has no button over it, a handle goes through the chapters ($layout ${size.width.toInt()}x${size.height.toInt()})", (t) async {
      await title(t, layout: layout, size: size, style: 'auto');
      for (var i = 0; handle().evaluate().isEmpty && i < 60; i++) {
        final list = find.byType(BrowseRows, skipOffstage: false).evaluate().isEmpty ? mainList(t)! : pageOf(t);
        list.jumpTo(list.pixels + 100);
        await t.pumpAndSettle();
      }
      final g = await t.startGesture(t.getCenter(handle()), kind: layout == 'touch' ? PointerDeviceKind.touch : PointerDeviceKind.mouse);
      await turn(t, g, Offset(0, size.height), steps: 30);
      expect(at(t), '1');
      expect(t.getBottomLeft(handle()).dy, lessThanOrEqualTo(size.height));
      expect(row(1).hitTestable(), findsOneWidget);
      await turn(t, g, Offset(0, -size.height * 2), steps: 30);
      expect(at(t), '1050');
      await g.up();
      await t.pumpAndSettle();
      expect(row(1050).hitTestable(), findsOneWidget);
      final page = pageOf(t);
      page.jumpTo(page.pixels + 600);
      await t.pumpAndSettle();
      expect(int.parse(at(t)), lessThan(1050));
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  Future<Gallery> reader(WidgetTester t, int n, {String layout = 'desktop', Size size = const Size(400, 800), int? begun, String order = 'newest'}) async {
    await start(t, layout: layout, size: size);
    app.settings.set('detail.chapterOrder', order);
    final s = long(n);
    app.sources['ch'] = _Source(s);
    app.shelf.add(s);
    if (begun != null) app.history.record(s.chapterOf(s.chapters[begun - 1]), 1);
    await t.pumpWidget(MaterialApp(home: Scaffold(body: ReaderChapterList(s.chapterOf(s.chapters.last), onRead: (_, _, _) async {}))));
    await t.pumpAndSettle();
    return s;
  }

  testWidgets('pulled half its way, the handle is at half the chapters, and says which', (t) async {
    await reader(t, 3612);
    expect(at(t), '3612');
    final list = t.getRect(find.byType(ChapterBrowse)), from = t.getCenter(handle());
    // It starts and ends 8 from the list's edges.
    final way = list.height - 16 - t.getSize(handle()).height;
    final g = await t.startGesture(from, kind: PointerDeviceKind.mouse);
    await g.moveBy(const Offset(0, 5));
    final n = await built(() async {
      await g.moveBy(Offset(0, way / 2));
      await t.pump();
    });
    expect(n, lessThan(60));
    expect(int.parse(at(t)), inInclusiveRange(1804, 1809));
    expect(find.descendant(of: find.byType(ChapterBrowse), matching: find.text('Chapter ${at(t)}')), findsWidgets);
    expect(t.getCenter(handle()).dy, closeTo(from.dy + way / 2, 1));
    // To the side it changes nothing.
    final now = at(t);
    await turn(t, g, const Offset(-200, 0));
    expect(at(t), now);
    await g.up();
    await t.pumpAndSettle();
    expect(at(t), now);
    await t.pumpWidget(const SizedBox());
  });

  for (final (layout, size) in const [('touch', Size(844, 390)), ('desktop', Size(1896, 1030)), ('desktop', Size(1400, 860)), ('desktop', Size(941, 1030)), ('desktop', Size(640, 700))]) {
    for (final bars in layout == 'desktop' ? ['off', 'always'] : ['off']) {
      testWidgets('the handle covers no button or row ($layout ${size.width.toInt()}x${size.height.toInt()}, scrollbars $bars)', (t) async {
        await title(t, layout: layout, size: size, style: 'auto', scrollbars: bars);
        for (var i = 0; handle().evaluate().isEmpty && i < 60; i++) {
          final list = find.byType(BrowseRows, skipOffstage: false).evaluate().isEmpty ? mainList(t)! : pageOf(t);
          list.jumpTo(list.pixels + 20);
          await t.pumpAndSettle();
        }
        // All of its way, from the first chapters to the last.
        final at = t.getRect(handle()), way = Rect.fromLTRB(at.left, at.top, at.right, size.height);
        final buttons = find.descendant(of: find.byType(ChapterBrowse), matching: find.byWidgetPredicate((w) => w is ButtonStyleButton || w is IconButton || w is SectionRow));
        expect(buttons, findsWidgets);
        for (final b in buttons.evaluate()) {
          expect(t.getRect(find.byWidget(b.widget).first).overlaps(way), isFalse, reason: '${b.widget}');
        }
        await t.pumpWidget(const SizedBox());
      });
    }
  }

  testWidgets('in the reader it covers no row, and the wheel and a middle click work over it', (t) async {
    await reader(t, 400);
    final c = t.getCenter(handle());
    for (final b in find.descendant(of: find.byType(ChapterBrowse), matching: find.byType(SectionRow)).evaluate()) {
      expect(t.getRect(find.byWidget(b.widget).first).right, lessThanOrEqualTo(t.getRect(handle()).left));
    }
    final was = pageOf(t).pixels, mouse = TestPointer(1, PointerDeviceKind.mouse);
    await t.sendEventToBinding(mouse.hover(c));
    await t.sendEventToBinding(mouse.scroll(const Offset(0, 120)));
    await t.pumpAndSettle();
    expect(pageOf(t).pixels, greaterThan(was));
    await t.tapAt(c, kind: PointerDeviceKind.mouse, buttons: kMiddleMouseButton);
    await t.pump();
    expect(find.byIcon(Icons.unfold_more), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the handle shows while the mouse is over the chapters', (t) async {
    await reader(t, 400);
    double shown() => t.widget<AnimatedOpacity>(find.ancestor(of: handle(), matching: find.byType(AnimatedOpacity)).first).opacity;
    expect(shown(), 0);
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: t.getCenter(find.byType(ChapterBrowse)));
    await t.pumpAndSettle();
    expect(shown(), 1);
    await mouse.moveTo(Offset.zero);
    await t.pumpAndSettle();
    expect(shown(), 0);
    await mouse.removePointer();
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a click under the handle goes there, and the keys go on from it', (t) async {
    await reader(t, 400);
    final list = t.getRect(find.byType(ChapterBrowse));
    await t.tapAt(Offset(t.getCenter(handle()).dx, list.center.dy), kind: PointerDeviceKind.mouse);
    await t.pumpAndSettle();
    expect(int.parse(at(t)), inInclusiveRange(198, 203));
    await t.sendKeyEvent(LogicalKeyboardKey.home);
    await t.sendKeyEvent(LogicalKeyboardKey.pageUp);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pumpAndSettle();
    expect(at(t), '102');
    await t.pumpWidget(const SizedBox());
  });

  group('a middle click', () {
    Future<(TestGesture, Offset)> click(WidgetTester t, {bool hold = false}) async {
      await reader(t, 3612);
      final from = t.getCenter(find.byType(ChapterBrowse));
      final g = await t.createGesture(kind: PointerDeviceKind.mouse, buttons: kMiddleMouseButton);
      await g.addPointer(location: from);
      await g.down(from);
      if (!hold) await g.up();
      await t.pump();
      return (g, from);
    }

    Future<double> after(WidgetTester t, Duration d) async {
      final was = pageOf(t).pixels;
      for (var ms = 0; ms < d.inMilliseconds; ms += 16) {
        await t.pump(const Duration(milliseconds: 16));
      }
      return pageOf(t).pixels - was;
    }

    testWidgets('scrolls by how far the mouse is from it, until the next click', (t) async {
      final (g, from) = await click(t);
      expect(find.byIcon(Icons.unfold_more), findsOneWidget);
      expect(await after(t, const Duration(milliseconds: 200)), 0);
      await g.moveTo(from + const Offset(0, 40));
      final slow = await after(t, const Duration(milliseconds: 500));
      expect(slow, inExclusiveRange(5, 400));
      await g.moveTo(from + const Offset(0, 300));
      await after(t, const Duration(milliseconds: 2300));
      expect(pageOf(t).pixels, pageOf(t).maxScrollExtent, reason: 'the whole list in about two seconds');
      await g.moveTo(from - const Offset(0, 100));
      expect(await after(t, const Duration(milliseconds: 300)), lessThan(-50));
      // The click that ends it opens no chapter.
      await g.down(from - const Offset(0, 100));
      await g.up();
      await t.pump();
      expect(find.byIcon(Icons.unfold_more), findsNothing);
      expect(await after(t, const Duration(milliseconds: 300)), 0);
      await g.removePointer();
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('held, scrolls until it is let go', (t) async {
      final (g, _) = await click(t, hold: true);
      await g.moveBy(const Offset(0, 150));
      expect(await after(t, const Duration(milliseconds: 200)), greaterThan(0));
      await g.up();
      await t.pump();
      expect(await after(t, const Duration(milliseconds: 200)), 0);
      await g.removePointer();
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('ends with Escape, and with the page', (t) async {
      final (g, _) = await click(t);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pump();
      expect(find.byIcon(Icons.unfold_more), findsNothing);
      await g.down(t.getCenter(find.byType(ChapterBrowse)));
      await g.up();
      await t.pump();
      expect(find.byIcon(Icons.unfold_more), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await g.moveBy(const Offset(0, 50));
      await t.pump(const Duration(seconds: 1));
      expect(t.takeException(), isNull);
      await g.removePointer();
    });
  });

  testWidgets("oldest first, the newest is the list's end", (t) async {
    await reader(t, 400, order: 'oldest');
    await key(t, LogicalKeyboardKey.home);
    expect(pageOf(t).pixels, lessThan(60));
    await key(t, LogicalKeyboardKey.end);
    expect(pageOf(t).pixels, pageOf(t).maxScrollExtent);
    expect(at(t), '400');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a screen reader gets its name, where it is and a step either way', (t) async {
    await reader(t, 400);
    final handle = t.ensureSemantics();
    await t.pump();
    final node = t.getSemantics(find.bySemanticsLabel('Go to a chapter'));
    expect(node.value, '400');
    node.owner!.performAction(node.id, SemanticsAction.decrease);
    await t.pumpAndSettle();
    expect(at(t), '399');
    handle.dispose();
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a short list has none, nor does one with browsing turned off', (t) async {
    await reader(t, 99);
    expect(handle(), findsNothing);
    await reader(t, 400);
    expect(handle(), findsOneWidget);
    app.settings.set('chapters.browse', false);
    await t.pumpAndSettle();
    expect(handle(), findsNothing);
    await t.pumpWidget(const SizedBox());
  });
}
