// Jumps with the slider and the way back, and keys held down.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/reading.dart';
import 'package:hon/core/reading_mode.dart';
import 'package:hon/ui/reader_screen.dart';
import 'package:material_ui/material_ui.dart';

import 'reader_end_test.dart' show first, second, pages, load;
import 'reading_mode_test.dart' show start;

Future<void> open(WidgetTester t, {String mode = 'ltr', String layout = 'desktop'}) async {
  await start(t);
  if (layout == 'desktop') t.view.physicalSize = const Size(1280, 800);
  app.settings
    ..set('ui.layout', layout)
    ..set('reader.pageNumber', true);
  final files = await pages(t);
  app.settings.pickMode(first, mode, tall: true);
  Future<Neighbour?> next(Gallery g, int d) async => d < 0 || g.key == second.key ? null : Neighbour(label: 'Chapter 0', load: () async => (gallery: second, pages: files));
  await t.pumpWidget(MaterialApp(home: ReaderScreen(first, pages: files, start: 1, chapters: next)));
  await load(t);
}

Future<void> hold(WidgetTester t, LogicalKeyboardKey k, int repeats) async {
  await t.sendKeyDownEvent(k);
  for (var i = 0; i < repeats; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
    await t.pump(const Duration(milliseconds: 40));
    await t.sendKeyRepeatEvent(k);
  }
  await t.sendKeyUpEvent(k);
  await load(t);
  await t.pump(const Duration(milliseconds: 400));
}

void main() {
  for (final layout in ['desktop', 'touch']) {
    testWidgets('dragging the slider to the end and going back leaves the chapter unread, where it was ($layout)', (t) async {
      await open(t, layout: layout);
      await t.tapAt(t.getCenter(find.byType(ReaderScreen)));
      await t.pump(const Duration(milliseconds: 600));
      final slider = find.byType(Slider);
      expect(find.byTooltip('Back to page 2'), findsNothing);
      final f = await t.startGesture(t.getTopLeft(slider) + Offset(t.getSize(slider).width * .3, t.getSize(slider).height / 2));
      for (var i = 0; i < 10; i++) {
        await f.moveBy(Offset(t.getSize(slider).width * .08, 0));
        await t.pump(const Duration(milliseconds: 16));
      }
      expect(app.history.of(first)!.page, 1, reason: 'nothing turns until it is let go');
      await f.up();
      await load(t);
      expect(app.history.finished(first), isFalse);
      await t.tap(find.byTooltip('Back to page 2'));
      await load(t);
      expect(app.history.of(first)!.page, 1);
      expect(app.history.finished(first), isFalse);
      expect(find.byTooltip('Back to page 2'), findsNothing);
      await t.pumpWidget(const SizedBox());
    });
  }

  for (final mode in ['ltr', 'webtoon']) {
    testWidgets("a held key stops at the chapter's end, and a new press goes on ($mode)", (t) async {
      await open(t, mode: mode);
      await hold(t, LogicalKeyboardKey.arrowRight, 120);
      expect(app.history.of(first)!.page, 4);
      expect(app.history.of(second), isNull);
      for (var i = 0; i < 2 && app.history.of(second) == null; i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await load(t);
        await t.pump(const Duration(milliseconds: 400));
      }
      expect(app.history.of(second)?.page, 0);
      await hold(t, LogicalKeyboardKey.arrowRight, 20);
      expect(app.history.of(second)!.page, greaterThan(0), reason: 'and holding it goes on there');
      await t.pumpWidget(const SizedBox());
    });
  }

  for (final mode in ['ltr', 'webtoon']) {
    testWidgets('reading on past missing chapters says which ($mode)', (t) async {
      await start(t);
      final files = await pages(t);
      app.settings.pickMode(first, mode, tall: true);
      await t.pumpWidget(MaterialApp(home: ReaderScreen(first, pages: files, start: 4, chapters: (g, d) async => d < 0 || g.key == second.key
          ? null
          : Neighbour(label: 'Chapter 0', missing: const [(13, 14)], load: () async => (gallery: second, pages: files)))));
      await load(t);
      // On the strip the gap already shows under the short last page.
      if (mode == 'ltr') expect(find.text('Missing chapters 13–14'), findsNothing);
      for (var i = 0; i < 6 && find.text('Missing chapters 13–14').evaluate().isEmpty; i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await load(t);
      }
      expect(find.text('Missing chapters 13–14'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('holding the key for the bars shows them once', (t) async {
    await open(t);
    final key = app.settings.keysFor('menu').first;
    await hold(t, LogicalKeyboardKey.knownLogicalKeys.firstWhere((k) => k.keyLabel.toLowerCase() == key.toLowerCase()), 3);
    expect(find.byType(Slider), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
}
