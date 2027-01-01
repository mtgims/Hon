// The ruler for a long list of chapters.
import 'package:flutter/gestures.dart' show PointerDeviceKind, PointerScrollEvent, kSecondaryButton;
import 'package:flutter/semantics.dart' show SemanticsAction;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/work.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/chapter_ruler.dart';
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

/// The ruler, in the bar's place or under the list.
Finder ruler() => find.byWidgetPredicate((w) => w is Semantics && w.properties.label == 'Go to a chapter');
String at(WidgetTester t) => t.widget<Semantics>(ruler()).properties.value!;

/// Continue.
Finder button() => find.byType(TurnsChapters);

/// Turns the ruler with a key, once a tap on its middle gave it the focus.
Future<void> key(WidgetTester t, LogicalKeyboardKey k) async {
  await t.tap(ruler());
  await t.sendKeyEvent(k);
  await t.pumpAndSettle();
}

ScrollPosition pageOf(WidgetTester t) => Scrollable.of(t.element(find.byType(RulerRows, skipOffstage: false)), axis: Axis.vertical).position;

Future<void> turn(WidgetTester t, TestGesture g, Offset by, {int steps = 20}) async {
  for (var i = 0; i < steps; i++) {
    await g.moveBy(by / steps.toDouble());
    await t.pump(const Duration(milliseconds: 8));
  }
}

void main() {
  Future<void> title(WidgetTester t, {String layout = 'touch', Size size = const Size(390, 844), String style = 'material', bool hint = false}) async {
    await start(t, layout: layout, size: size, style: style);
    if (!hint) app.settings.rulerHints = 3;
    final s = long(1050);
    app.sources['ch'] = _Source(s);
    await t.pumpWidget(const ReaderApp());
    await t.pumpAndSettle();
    nav.keys['library']!.currentState!.push(MaterialPageRoute<void>(builder: (_) => DetailScreen(s)));
    await t.pumpAndSettle();
  }

  for (final style in ['material', 'ios']) {
    testWidgets("Continue turns through the title's chapters, with the ruler in the bar's place ($style)", (t) async {
      await title(t, style: style);
      for (var i = 0; nav.bars.hidden < 1 && i < 10; i++) {
        await t.drag(find.byType(DetailScreen), const Offset(0, -300));
        await t.pumpAndSettle();
      }
      expect(nav.bars.hidden, 1);
      expect(ruler(), findsNothing);

      final g = await t.startGesture(t.getCenter(button()));
      await turn(t, g, const Offset(12, 0), steps: 2);
      await t.pumpAndSettle();
      expect(nav.bars.hidden, 0);
      expect(t.getTopLeft(ruler()).dy, greaterThanOrEqualTo(t.getBottomLeft(button()).dy), reason: 'under the button, over nothing');
      expect(t.getBottomLeft(ruler()).dy, lessThanOrEqualTo(844));
      final before = t.getCenter(button());

      // To the right is towards the first, and only the rows on the way are built.
      final n = await built(() => turn(t, g, const Offset(130, 0), steps: 1));
      expect(n, lessThan(60));
      final far = int.parse(at(t));
      expect(far, inInclusiveRange(450, 700));
      expect(row(far).hitTestable(), findsOneWidget);

      // At the end of the list nothing moves under the finger.
      for (var i = 0; i < 30; i++) {
        await turn(t, g, const Offset(12, 0), steps: 1);
        expect(t.getCenter(button()), before);
      }
      expect(at(t), '1');
      expect(row(1).hitTestable(), findsOneWidget);
      expect(find.byType(DetailScreen), findsOneWidget, reason: "it wasn't tapped");
      await g.up();
      await t.pump(const Duration(milliseconds: 900));
      expect(ruler(), findsOneWidget);
      await t.pump(const Duration(milliseconds: 200));
      await t.pumpAndSettle();
      expect(ruler(), findsNothing);
      expect(nav.bars.hidden, 0);
      expect(t.getCenter(button()), before);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('holding Continue, or a right-click on it, brings the ruler too', (t) async {
    await title(t);
    await t.drag(find.byType(DetailScreen), const Offset(0, -900));
    await t.pumpAndSettle();
    final g = await t.startGesture(t.getCenter(button()));
    await t.pump(const Duration(milliseconds: 600));
    expect(ruler(), findsOneWidget);
    final from = int.parse(at(t));
    await turn(t, g, const Offset(60, 0));
    expect(int.parse(at(t)), lessThan(from - 100));
    await g.up();
    await t.pump(const Duration(milliseconds: 1100));
    await t.pumpAndSettle();
    expect(ruler(), findsNothing);
    await t.tap(button(), buttons: kSecondaryButton);
    await t.pumpAndSettle();
    expect(ruler(), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('above the chapters Continue is only a button', (t) async {
    await title(t, size: const Size(390, 560));
    await t.drag(button(), const Offset(150, 0));
    await t.pumpAndSettle();
    expect(ruler(), findsNothing);
    expect(mainList(t)!.pixels, 0);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the bar says how Continue is dragged, until it was or three times', (t) async {
    await title(t, size: const Size(390, 560), hint: true);
    Finder hint() => find.text('Drag the large button to move through the chapters');
    expect(hint(), findsNothing);
    await t.drag(find.byType(DetailScreen), const Offset(0, -900));
    await t.pumpAndSettle();
    expect(hint().hitTestable(), findsOneWidget);
    await t.pump(const Duration(milliseconds: 4100));
    await t.pumpAndSettle();
    expect(hint(), findsNothing);
    expect(app.settings.rulerHints, 1);
    await t.drag(find.byType(DetailScreen), const Offset(0, -300));
    await t.pumpAndSettle();
    expect(hint(), findsNothing, reason: 'once a visit');
    await t.drag(button(), const Offset(60, 0));
    await t.pumpAndSettle();
    expect(app.settings.rulerHints, 3);
    await t.pumpWidget(const SizedBox());
  });

  for (final (layout, size) in const [('touch', Size(844, 390)), ('desktop', Size(1400, 860)), ('desktop', Size(640, 700))]) {
    testWidgets("where the title's page has no bar, the ruler is under its chapters ($layout ${size.width.toInt()}x${size.height.toInt()})", (t) async {
      await title(t, layout: layout, size: size, style: 'auto');
      for (var i = 0; ruler().hitTestable().evaluate().isEmpty && i < 60; i++) {
        final list = find.byType(RulerRows, skipOffstage: false).evaluate().isEmpty ? mainList(t)! : pageOf(t);
        list.jumpTo(list.pixels + 100);
        await t.pumpAndSettle();
      }
      expect(t.getBottomLeft(ruler()).dy, lessThanOrEqualTo(size.height));
      await key(t, LogicalKeyboardKey.home);
      expect(at(t), '1');
      expect(row(1).hitTestable(), findsOneWidget, reason: 'the last row is clear of the ruler');
      await key(t, LogicalKeyboardKey.end);
      expect(at(t), '1050');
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

  for (final layout in ['touch', 'desktop']) {
    testWidgets('one swipe goes through 3,612 chapters, and with the finger up it goes one by one ($layout)', (t) async {
      await reader(t, 3612, layout: layout);
      expect(at(t), '3612');
      final g = await t.startGesture(t.getCenter(ruler()) - const Offset(150, 0));
      await turn(t, g, const Offset(320, 0), steps: 40);
      expect(at(t), '1');
      await turn(t, g, const Offset(-150, 0), steps: 40);
      final before = int.parse(at(t));
      expect(before, inInclusiveRange(1600, 2000));
      // Straight up moves nothing.
      await turn(t, g, const Offset(0, -300));
      expect(int.parse(at(t)), before);
      await turn(t, g, const Offset(-40, 0));
      expect(int.parse(at(t)) - before, inInclusiveRange(4, 6));
      await g.up();
      await t.pumpAndSettle();
      expect(row(int.parse(at(t))).hitTestable(), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('a tap goes there, and near where the user stopped goes to that chapter', (t) async {
    final s = await reader(t, 400, begun: 2);
    app.history.record(s.chapterOf(s.chapters[300]), 1);
    await t.pumpAndSettle();
    await key(t, LogicalKeyboardKey.end);
    // 400 chapters in 300 pixels: 301 is 74 pixels to the left.
    await t.tapAt(t.getCenter(ruler()) - const Offset(80, 0));
    await t.pumpAndSettle();
    expect(at(t), '301');
    expect(row(301).hitTestable(), findsOneWidget);
    await t.tapAt(t.getCenter(ruler()) - const Offset(75, 0));
    await t.pumpAndSettle();
    expect(at(t), '201');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('with animations, the ruler turns to a place tapped', (t) async {
    await reader(t, 400, layout: 'touch');
    app.settings.set('theme.motion', 'on');
    await t.pumpAndSettle();
    await t.tapAt(t.getCenter(ruler()) - const Offset(150, 0));
    await t.pump();
    await t.pump(const Duration(milliseconds: 150));
    expect(int.parse(at(t)), inInclusiveRange(201, 399));
    await t.pumpAndSettle();
    expect(at(t), '200');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the keys and the wheel turn it, and a scroll within a row redraws nothing', (t) async {
    await reader(t, 400);
    await key(t, LogicalKeyboardKey.home);
    await t.sendKeyEvent(LogicalKeyboardKey.pageUp);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pumpAndSettle();
    expect(at(t), '102');
    await t.sendEventToBinding(PointerScrollEvent(position: t.getCenter(ruler()), kind: PointerDeviceKind.mouse, scrollDelta: const Offset(0, 100)));
    await t.pumpAndSettle();
    expect(int.parse(at(t)), inInclusiveRange(85, 101));
    final now = t.widget(ruler());
    pageOf(t).jumpTo(pageOf(t).pixels + 3);
    await t.pumpAndSettle();
    expect(t.widget(ruler()), same(now));
    await t.pumpWidget(const SizedBox());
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

  testWidgets('with a screen reader the ruler stays in the bar until the list is touched', (t) async {
    await title(t);
    t.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(accessibleNavigation: true);
    addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await t.drag(find.byType(DetailScreen), const Offset(0, -900));
    await t.pumpAndSettle();
    await t.tap(button(), buttons: kSecondaryButton);
    await t.pump(const Duration(seconds: 3));
    expect(ruler(), findsOneWidget);
    await t.tapAt(const Offset(5, 400));
    await t.pumpAndSettle();
    expect(ruler(), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a short list has none, nor does one with the ruler turned off', (t) async {
    await reader(t, 99);
    expect(ruler(), findsNothing);
    await reader(t, 400);
    expect(ruler(), findsOneWidget);
    app.settings.set('chapters.ruler', false);
    await t.pumpAndSettle();
    expect(ruler(), findsNothing);
    await t.pumpWidget(const SizedBox());
  });
}
