// The dial over a long list of chapters.
import 'package:flutter/gestures.dart' show PointerDeviceKind, PointerScrollEvent;
import 'package:flutter/semantics.dart' show SemanticsAction;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/work.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/chapter_dial.dart';
import 'package:hon/ui/detail_screen.dart';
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

/// Opens the dial when it's folded, and taps [name] on it.
Future<void> goTo(WidgetTester t, String name) async {
  if (open().evaluate().isEmpty) await t.tap(middle());
  await t.pumpAndSettle();
  await t.tap(find.descendant(of: find.byType(ChapterDial), matching: find.widgetWithText(TextButton, name)).hitTestable());
  await t.pumpAndSettle();
}
Finder stopped() => find.widgetWithText(TextButton, 'Where you stopped').hitTestable();

/// The number on the dial's middle button, between the first and the newest.
Finder middle() => find.descendant(of: find.byWidgetPredicate((w) => w is Semantics && w.properties.label == 'Go to a chapter'), matching: find.byType(FilledButton));
Finder open() => find.byWidgetPredicate((w) => w is CustomPaint && '${w.painter.runtimeType}' == '_Face');
String at(WidgetTester t) => t.widget<Text>(find.descendant(of: middle(), matching: find.byType(Text))).data!;

ScrollPosition pageOf(WidgetTester t) => Scrollable.of(t.element(find.byType(DialRows, skipOffstage: false)), axis: Axis.vertical).position;

Future<void> turn(WidgetTester t, TestGesture g, Offset by, {int steps = 20}) async {
  for (var i = 0; i < steps; i++) {
    await g.moveBy(by / steps.toDouble());
    await t.pump(const Duration(milliseconds: 8));
  }
}

void main() {
  for (final (layout, size, style) in const [
    ('touch', Size(390, 844), 'material'),
    ('touch', Size(390, 844), 'ios'),
    ('touch', Size(844, 390), 'material'),
    ('desktop', Size(1400, 860), 'auto'),
    ('desktop', Size(640, 700), 'auto'),
  ]) {
    testWidgets("the title's page is turned through, and only the rows there are built ($layout ${size.width.toInt()}x${size.height.toInt()} $style)", (t) async {
      await start(t, layout: layout, size: size, style: style);
      final s = long(1050);
      app.sources['ch'] = _Source(s);
      await t.pumpWidget(const ReaderApp());
      await t.pumpAndSettle();
      nav.keys['library']!.currentState!.push(MaterialPageRoute<void>(builder: (_) => DetailScreen(s)));
      await t.pumpAndSettle();
      for (var i = 0; middle().hitTestable().evaluate().isEmpty && i < 60; i++) {
        final list = find.byType(DialRows, skipOffstage: false).evaluate().isEmpty ? mainList(t)! : pageOf(t);
        list.jumpTo(list.pixels + 100);
        await t.pumpAndSettle();
      }
      final page = pageOf(t);
      expect(t.getBottomLeft(middle()).dy, lessThan(size.height));

      final n = await built(() async {
        await goTo(t, 'First');
      });
      expect(n, lessThan(60));
      expect(at(t), '1');
      expect(row(1).hitTestable(), findsOneWidget, reason: 'the last row is clear of the buttons');

      await goTo(t, 'Last');
      expect(at(t), '1050');
      expect(row(1050).hitTestable(), findsOneWidget);

      // By hand, the chapter at the top is the one it says.
      page.jumpTo(page.pixels + 1);
      await t.pumpAndSettle();
      expect(at(t), '1050');
      // In line with what points at the dial.
      expect(t.getCenter(middle()).dx, closeTo(t.getCenter(find.byType(ChapterDial)).dx, .5));

      // To the right is towards the first.
      final g = await t.startGesture(t.getCenter(middle()));
      await turn(t, g, const Offset(120, 0));
      final far = int.parse(at(t));
      expect(far, inInclusiveRange(400, 800));
      expect(row(far).hitTestable(), findsOneWidget);
      await g.up();
      await t.pumpAndSettle();
      expect(int.parse(at(t)), far);
      expect(t.takeException(), isNull);

      // The list follows by hand too, and folds the dial.
      page.jumpTo(page.pixels + 600);
      await t.pumpAndSettle();
      expect(int.parse(at(t)), lessThan(far));
      await t.pumpWidget(const SizedBox());
    });
  }

  for (final style in ['material', 'ios']) {
    testWidgets("turned to the list's end, the dial stays where it is, and the bar comes back once it folds ($style)", (t) async {
      await start(t, layout: 'touch', size: const Size(390, 844), style: style);
      final s = long(1050);
      app.sources['ch'] = _Source(s);
      await t.pumpWidget(const ReaderApp());
      await t.pumpAndSettle();
      nav.keys['library']!.currentState!.push(MaterialPageRoute<void>(builder: (_) => DetailScreen(s)));
      await t.pumpAndSettle();
      for (var i = 0; nav.bars.hidden < 1 && i < 10; i++) {
        await t.drag(find.byType(DetailScreen), const Offset(0, -300));
        await t.pumpAndSettle();
      }
      expect(nav.bars.hidden, 1);
      final g = await t.startGesture(t.getCenter(middle())), before = t.getCenter(middle());
      for (var i = 0; i < 40; i++) {
        await turn(t, g, const Offset(12, 0), steps: 1);
        expect(t.getCenter(middle()), before);
      }
      expect(at(t), '1');
      await g.up();
      await t.pumpAndSettle();
      expect(t.getCenter(middle()), before);
      expect(find.widgetWithIcon(FilledButton, Icons.menu_book).hitTestable(), findsNothing, reason: "the page's own buttons make room");
      await t.tap(middle());
      await t.pumpAndSettle();
      expect(nav.bars.hidden, 0);
      expect(open(), findsNothing);
      expect(find.widgetWithIcon(FilledButton, Icons.menu_book).hitTestable(), findsOneWidget);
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

  for (final layout in ['touch', 'desktop']) {
    testWidgets('one swipe goes through 3,612 chapters, and with the finger up it goes one by one ($layout)', (t) async {
      await reader(t, 3612, layout: layout);
      expect(at(t), '3612');
      final g = await t.startGesture(t.getCenter(middle()));
      await turn(t, g, const Offset(190, 0), steps: 40);
      await turn(t, g, const Offset(-190, 0), steps: 40);
      await turn(t, g, const Offset(190, 0), steps: 40);
      expect(int.parse(at(t)), lessThan(1900));
      // Straight up moves nothing.
      final before = int.parse(at(t));
      await turn(t, g, const Offset(0, -300));
      expect(int.parse(at(t)), before);
      await turn(t, g, const Offset(-20, 0));
      expect(int.parse(at(t)) - before, inInclusiveRange(3, 6));
      await g.up();
      await t.pumpAndSettle();
      expect(row(int.parse(at(t))).hitTestable(), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('where the user stopped is a tap away on the open dial', (t) async {
    await reader(t, 400, begun: 2);
    expect(stopped(), findsNothing);
    await t.tap(middle());
    await t.pumpAndSettle();
    await t.tap(stopped());
    await t.pumpAndSettle();
    expect(at(t), '2', reason: 'the end of the list keeps it from the top');
    expect(row(2).hitTestable(), findsOneWidget);
    expect(pageOf(t).pixels, pageOf(t).maxScrollExtent);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('reading on moves where the user stopped, and a scroll within a row redraws nothing', (t) async {
    final s = await reader(t, 400, begun: 2);
    app.history.record(s.chapterOf(s.chapters[300]), 1);
    await t.pumpAndSettle();
    await t.tap(middle());
    await t.pumpAndSettle();
    await t.tap(stopped());
    await t.pumpAndSettle();
    expect(row(301).hitTestable(), findsOneWidget);
    final now = at(t), button = t.widget(middle());
    pageOf(t).jumpTo(pageOf(t).pixels + 3);
    await t.pumpAndSettle();
    expect(at(t), now);
    expect(t.widget(middle()), same(button));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('left alone for a second, the dial folds', (t) async {
    await reader(t, 400, layout: 'touch');
    await t.tap(middle());
    await t.pump(const Duration(milliseconds: 900));
    expect(open(), findsOneWidget);
    // A finger on it, still or not, keeps it.
    final g = await t.startGesture(t.getCenter(middle()));
    await t.pump(const Duration(seconds: 3));
    await turn(t, g, const Offset(40, 0));
    await t.pump(const Duration(seconds: 3));
    expect(open(), findsOneWidget);
    final was = at(t);
    await g.up();
    await t.pump(const Duration(milliseconds: 900));
    expect(open(), findsOneWidget);
    await t.pump(const Duration(milliseconds: 200));
    await t.pumpAndSettle();
    expect(open(), findsNothing);
    expect(at(t), was);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a mouse over the dial, or a screen reader, keeps it open', (t) async {
    await reader(t, 400);
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: t.getCenter(middle()));
    await t.tap(middle());
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 3));
    expect(open(), findsOneWidget);
    await mouse.moveTo(const Offset(200, 20));
    await t.pump(const Duration(milliseconds: 1100));
    await t.pumpAndSettle();
    expect(open(), findsNothing);

    t.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(accessibleNavigation: true);
    addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await t.pumpAndSettle();
    await t.tap(middle());
    await t.pump(const Duration(seconds: 3));
    expect(open(), findsOneWidget);
    await mouse.removePointer();
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('with animations, the dial turns to a place before it folds', (t) async {
    await reader(t, 400, layout: 'touch');
    app.settings.set('theme.motion', 'on');
    await t.pumpAndSettle();
    await t.tap(middle());
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    await t.tap(find.widgetWithText(TextButton, 'First'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 150));
    expect(int.parse(at(t)), inInclusiveRange(2, 399));
    expect(open(), findsOneWidget);
    await t.pumpAndSettle();
    expect(at(t), '1');
    expect(row(1).hitTestable(), findsOneWidget);
    expect(open(), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a tap on the dial turns it there, and one on the list only folds it', (t) async {
    await reader(t, 400);
    await goTo(t, 'First');
    await t.tap(middle());
    await t.pumpAndSettle();
    await t.tapAt(t.getCenter(find.text('200')));
    await t.pumpAndSettle();
    expect(int.parse(at(t)), inInclusiveRange(192, 208));
    final was = at(t);
    expect(open(), findsOneWidget);
    await t.tapAt(t.getTopLeft(find.byType(ChapterDial)) + const Offset(200, 20));
    await t.pumpAndSettle();
    expect(open(), findsNothing);
    expect(at(t), was);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the keys and the wheel turn the open dial', (t) async {
    await reader(t, 400);
    await goTo(t, 'First');
    await t.tap(middle());
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.pageUp);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pumpAndSettle();
    expect(at(t), '102');
    await t.sendKeyEvent(LogicalKeyboardKey.end);
    await t.pumpAndSettle();
    expect(at(t), '400');
    await t.sendEventToBinding(PointerScrollEvent(position: t.getCenter(middle()), kind: PointerDeviceKind.mouse, scrollDelta: const Offset(0, 100)));
    await t.pumpAndSettle();
    expect(int.parse(at(t)), inInclusiveRange(380, 399));
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(open(), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets("oldest first, the newest is the list's end", (t) async {
    await reader(t, 400, order: 'oldest');
    await goTo(t, 'First');
    expect(pageOf(t).pixels, lessThan(60));
    await goTo(t, 'Last');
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

  testWidgets('a short list has none, nor does one with the dial turned off', (t) async {
    await reader(t, 99);
    expect(middle(), findsNothing);
    await reader(t, 400);
    expect(middle(), findsOneWidget);
    app.settings.set('chapters.dial', false);
    await t.pumpAndSettle();
    expect(middle(), findsNothing);
    await t.pumpWidget(const SizedBox());
  });
}
