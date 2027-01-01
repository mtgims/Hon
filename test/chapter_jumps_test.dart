// The line of places to jump to in a long list of chapters.
import 'package:flutter/gestures.dart' show PointerDeviceKind, PointerScrollEvent;
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/work.dart';
import 'package:hon/main.dart';
import 'package:hon/ui/chapter_jumps.dart';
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

Finder row(int n) => find.textContaining(RegExp('^Chapter $n(\\D|\$)'));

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

void main() {
  for (final (layout, size, style) in const [
    ('touch', Size(390, 844), 'material'),
    ('touch', Size(390, 844), 'ios'),
    ('touch', Size(844, 390), 'material'),
    ('desktop', Size(1400, 860), 'auto'),
    ('desktop', Size(640, 700), 'auto'),
  ]) {
    testWidgets('a jump puts its chapter near the top and builds only the rows there ($layout ${size.width.toInt()}px $style)', (t) async {
      await start(t, layout: layout, size: size, style: style);
      final s = long(1050);
      app.sources['ch'] = _Source(s);
      await t.pumpWidget(const ReaderApp());
      await t.pumpAndSettle();
      nav.keys['library']!.currentState!.push(MaterialPageRoute<void>(builder: (_) => DetailScreen(s)));
      await t.pumpAndSettle();
      for (var i = 0; find.byType(ChapterJumps).evaluate().isEmpty && i < 20; i++) {
        mainList(t)!.jumpTo(mainList(t)!.pixels + 200);
        await t.pump();
      }
      final page = Scrollable.of(t.element(find.byType(ChapterJumps)), axis: Axis.vertical).position;
      final place = find.descendant(of: find.byType(ChapterJumps), matching: find.text('500'));
      await t.ensureVisible(place);
      await t.pumpAndSettle();
      final n = await built(() async {
        await t.tap(place);
        await t.pumpAndSettle();
      });
      expect(n, lessThan(120));
      final top = t.getTopLeft(row(500).hitTestable()).dy;
      expect(top, lessThan(size.height * .75));
      expect(row(499).hitTestable(), findsOneWidget, reason: 'newest first, so the one before is under it');
      expect(t.takeException(), isNull);

      // The line is right over it, and a row under the line can't be tapped.
      final line = t.getRect(find.byType(ChapterJumps));
      expect(top, inInclusiveRange(line.bottom, line.bottom + 24));
      expect(row(501).hitTestable(), findsNothing);

      final deep = page.pixels;
      await t.tap(find.descendant(of: find.byType(ChapterJumps), matching: find.text('Top')));
      await t.pumpAndSettle();
      expect(page.pixels, 0);
      page.jumpTo(deep);
      await t.pumpAndSettle();

      // All the way back up, the list starts where it did.
      for (var i = 0; page.pixels > 0 && i < 400; i++) {
        page.jumpTo((page.pixels - 300).clamp(0, double.infinity));
        await t.pump();
      }
      await t.pumpAndSettle();
      for (var i = 0; row(1049).evaluate().isEmpty && i < 20; i++) {
        page.jumpTo(page.pixels + 100);
        await t.pump();
      }
      expect(t.getTopLeft(find.byType(ChapterJumps)).dy, lessThan(t.getTopLeft(row(1049)).dy));
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }

  for (final layout in ['touch', 'desktop']) {
    testWidgets('where the user stopped, near the end, is reached with the end of the list at the bottom ($layout)', (t) async {
      await start(t, layout: layout, size: layout == 'touch' ? const Size(390, 844) : const Size(1400, 860));
      final s = long(400);
      app.sources['ch'] = _Source(s);
      app.history.record(s.chapterOf(s.chapters[1]), 1);
      await t.pumpWidget(MaterialApp(home: DetailScreen(s)));
      await t.pumpAndSettle();
      await t.ensureVisible(find.byType(ChapterJumps));
      await t.pumpAndSettle();
      final page = Scrollable.of(t.element(find.byType(ChapterJumps)), axis: Axis.vertical).position;
      await t.tap(find.text('Where you stopped'));
      await t.pump();
      await t.pump();
      expect(page.pixels, page.maxScrollExtent);
      expect(row(2).hitTestable(), findsOneWidget);
      expect(row(1).hitTestable(), findsOneWidget);
      await t.pumpAndSettle();
      expect(page.pixels, page.maxScrollExtent);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('a mouse moves along the line with its wheel or the arrows, and the page stays', (t) async {
    await start(t, layout: 'desktop', size: const Size(400, 800));
    final s = long(3600);
    app.sources['ch'] = _Source(s);
    app.shelf.add(s);
    await t.pumpWidget(MaterialApp(home: Scaffold(body: ReaderChapterList(s.chapterOf(s.chapters.last), onRead: (_, _, _) async {}))));
    await t.pumpAndSettle();
    final page = Scrollable.of(t.element(find.byType(ChapterJumps)), axis: Axis.vertical).position, at = page.pixels;
    Finder place(String name) => find.descendant(of: find.byType(ChapterJumps), matching: find.text(name)).hitTestable();
    expect(place('3500'), findsOneWidget);
    expect(place('100'), findsNothing);
    final line = t.getCenter(find.byType(ChapterJumps));
    for (var i = 0; i < 40; i++) {
      await t.sendEventToBinding(PointerScrollEvent(position: line, kind: PointerDeviceKind.mouse, scrollDelta: const Offset(0, 100)));
      await t.pump();
    }
    expect(place('100'), findsOneWidget);
    expect(place('Top'), findsOneWidget);
    expect(page.pixels, at);
    final left = find.byTooltip('Scroll left'), before = t.getRect(left);
    for (var i = 0; i < 20; i++) {
      await t.tap(left, warnIfMissed: false);
      await t.pumpAndSettle();
    }
    expect(place('3500'), findsOneWidget);
    expect(t.getRect(left), before);
    await t.tap(place('3400'));
    await t.pumpAndSettle();
    expect(row(3400).hitTestable(), findsOneWidget);
    expect(page.pixels, isNot(at));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets("the places follow the list's order, and a short list has none", (t) async {
    await start(t, layout: 'desktop', size: const Size(1400, 860));
    List<String?> places() => [for (final x in t.widgetList<Text>(find.descendant(of: find.byType(ChapterJumps), matching: find.byType(Text)))) x.data];
    Future<void> open(Gallery s) async {
      app.sources['ch'] = _Source(s);
      await t.pumpWidget(MaterialApp(key: UniqueKey(), home: DetailScreen(s)));
      await t.pumpAndSettle();
    }

    await open(long(320));
    expect(places(), ['Top', '300', '200', '100']);
    app.settings.set('detail.chapterOrder', 'oldest');
    await t.pumpAndSettle();
    expect(places(), ['Top', '100', '200', '300']);
    await open(long(99));
    expect(find.byType(ChapterJumps), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets("the reader's list jumps too", (t) async {
    await start(t, layout: 'desktop', size: const Size(400, 800));
    final s = long(400);
    app.sources['ch'] = _Source(s);
    app.shelf.add(s);
    await t.pumpWidget(MaterialApp(home: Scaffold(body: ReaderChapterList(s.chapterOf(s.chapters.last), onRead: (_, _, _) async {}))));
    await t.pumpAndSettle();
    await t.tap(find.text('200'));
    await t.pumpAndSettle();
    expect(row(200).hitTestable(), findsOneWidget);
    expect(t.getTopLeft(row(200)).dy, lessThan(300));
    await t.pumpWidget(const SizedBox());
  });
}
