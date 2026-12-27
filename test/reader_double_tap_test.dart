// Taps and double-taps on a page: what shows at once, and how a zoom gets there.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/local_pages.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/reading.dart';
import 'package:hon/core/reading_mode.dart';
import 'package:hon/ui/reader_screen.dart';
import 'package:material_ui/material_ui.dart';

import 'reader_end_test.dart' as end;
import 'reading_mode_test.dart' show start;

const middle = Offset(187, 417), aside = Offset(150, 300);

Widget reader() => MaterialApp(
    home: ReaderScreen(Gallery(source: 'none', id: 'taps', title: 'Reading', pages: 6), pages: [for (var i = 0; i < 6; i++) FilePage(File('/nonexistent/$i.png'))]));

Future<void> doubleTap(WidgetTester t, Offset at) async {
  await t.tapAt(at);
  await t.pump(const Duration(milliseconds: 80));
  await t.tapAt(at);
  await t.pump();
}

Future<void> calm(WidgetTester t) async {
  for (var i = 0; i < 30; i++) {
    await t.pump(const Duration(milliseconds: 20));
  }
}

/// The page on screen as drawn: its scale and where its corner is.
({double scale, Offset at}) drawn(WidgetTester t, String mode) {
  if (mode == 'webtoon') {
    final r = t.getRect(find.byWidgetPredicate((w) => w.key is ValueKey<String> && (w.key! as ValueKey<String>).value.endsWith('#0-0')).first);
    return (scale: r.width / 375, at: r.topLeft);
  }
  final m = t.widget<InteractiveViewer>(find.byType(InteractiveViewer).hitTestable().first).transformationController!.value;
  return (scale: m.getMaxScaleOnAxis(), at: Offset(m.getTranslation().x, m.getTranslation().y));
}

void main() {
  for (final mode in ['ltr', 'rtl', 'vertical', 'webtoon']) {
    testWidgets('a double-tap zooms in and out over several frames, the spot under the finger still ($mode)', (t) async {
      await start(t);
      app.settings
        ..set('theme.animations', true)
        ..set('reader.mode', mode);
      await t.pumpWidget(reader());
      await calm(t);
      final before = drawn(t, mode);
      expect(before.scale, closeTo(1, .001));
      for (final out in [false, true]) {
        final from = drawn(t, mode);
        final spot = (aside - from.at) / from.scale;
        await doubleTap(t, aside);
        final seen = <double>[];
        for (var i = 0; i < 25; i++) {
          final d = drawn(t, mode);
          seen.add(d.scale);
          expect(((aside - d.at) / d.scale - spot).distance, lessThan(1.5), reason: 'at ${d.scale}');
          await t.pump(const Duration(milliseconds: 16));
        }
        final way = seen.where((s) => s > 1.02 && s < 2.48).toList();
        expect(way.length, greaterThan(6), reason: 'on the way: $seen');
        for (var i = 1; i < seen.length; i++) {
          expect(out ? seen[i - 1] - seen[i] : seen[i] - seen[i - 1], greaterThanOrEqualTo(-.0001));
        }
        expect(seen.last, closeTo(out ? 1 : 2.5, .001));
        await t.pump(const Duration(seconds: 1));
      }
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('a finger that lands while it zooms finds it done, and animations off zoom at once ($mode)', (t) async {
      await start(t);
      app.settings
        ..set('theme.animations', true)
        ..set('reader.mode', mode);
      await t.pumpWidget(reader());
      await calm(t);
      await doubleTap(t, middle);
      await t.pump(const Duration(milliseconds: 60));
      expect(drawn(t, mode).scale, lessThan(2.45));
      final finger = await t.startGesture(aside);
      await t.pump();
      expect(drawn(t, mode).scale, closeTo(2.5, .001));
      await finger.cancel();
      await t.pump(const Duration(seconds: 1));
      app.settings.set('theme.animations', false);
      await t.pump();
      await doubleTap(t, middle);
      expect(drawn(t, mode).scale, closeTo(1, .001));
      await t.pumpWidget(const SizedBox());
    });
  }

  group('the bars', () {
    late List<String> modes;
    Future<void> open(WidgetTester t) async {
      await start(t);
      app.settings.set('theme.animations', true);
      modes = [];
      final m = t.binding.defaultBinaryMessenger;
      m.setMockMethodCallHandler(SystemChannels.platform, (c) async {
        if (c.method == 'SystemChrome.setEnabledSystemUIMode') modes.add('${c.arguments}'.split('.').last);
        return null;
      });
      addTearDown(() => m.setMockMethodCallHandler(SystemChannels.platform, null));
      await t.pumpWidget(reader());
      await calm(t);
      modes.clear();
    }

    final bars = find.text('Reading');

    testWidgets('a double-tap never shows them, nor the system\u2019s, however long its second tap is held', (t) async {
      await open(t);
      for (final held in [20, 400]) {
        await t.tapAt(middle);
        for (var i = 0; i < 8; i++) {
          await t.pump(const Duration(milliseconds: 20));
          expect(bars, findsNothing);
        }
        final second = await t.startGesture(middle);
        for (var i = 0; i < held; i += 20) {
          await t.pump(const Duration(milliseconds: 20));
          expect(bars, findsNothing);
        }
        await second.up();
        for (var i = 0; i < 30; i++) {
          await t.pump(const Duration(milliseconds: 20));
          expect(bars, findsNothing);
        }
        expect(drawn(t, 'ltr').scale, closeTo(held == 20 ? 2.5 : 1, .01));
      }
      expect(modes, isEmpty);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('a tap shows them with the system\u2019s once no finger lands again, and takes them away', (t) async {
      await open(t);
      await t.tapAt(middle);
      await t.pump(const Duration(milliseconds: 180));
      await t.pump();
      expect(bars, findsOneWidget);
      expect(modes, ['edgeToEdge']);
      await calm(t);
      await t.tapAt(middle);
      await calm(t);
      expect(bars, findsNothing);
      expect(modes, ['edgeToEdge', 'immersiveSticky']);
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('a slow second tap still zooms, takes them back, and never reaches their buttons', (t) async {
      await open(t);
      await t.tapAt(middle);
      await calm(t);
      final play = t.getCenter(find.byIcon(Icons.play_arrow));
      await t.tapAt(middle);
      await calm(t);
      app.settings.set('reader.tapRight', 'menu');
      await t.pump();
      await t.tapAt(play);
      await t.pump(const Duration(milliseconds: 180));
      await t.pump(const Duration(milliseconds: 60));
      expect(bars, findsOneWidget);
      await t.tapAt(play);
      await calm(t);
      expect(drawn(t, 'ltr').scale, closeTo(2.5, .01));
      expect(bars, findsNothing);
      await t.tapAt(middle);
      await calm(t);
      expect(find.byIcon(Icons.play_arrow), findsOneWidget, reason: 'auto-advance was not started');
      await doubleTap(t, middle);
      await calm(t);
      expect(bars, findsOneWidget, reason: 'shown before the double-tap, shown after');
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('a scroll right after a tap doesn\u2019t lose the tap', (t) async {
      await open(t);
      app.settings.set('reader.mode', 'webtoon');
      await calm(t);
      await t.tapAt(middle);
      await t.pump(const Duration(milliseconds: 60));
      await t.dragFrom(middle, const Offset(0, -200));
      await calm(t);
      expect(bars, findsOneWidget);
      expect(drawn(t, 'webtoon').scale, closeTo(1, .001));
      await t.pumpWidget(const SizedBox());
    });

    testWidgets('with double-tap zoom off, a tap shows them on the next frame', (t) async {
      await open(t);
      app.settings.set('reader.doubleTapZoom', 1.0);
      await t.pump();
      await t.tapAt(middle);
      await t.pump();
      expect(bars, findsOneWidget);
      await t.pumpWidget(const SizedBox());
    });
  });

  for (final style in ['material', 'ios']) {
    testWidgets('the bars leave room for the system\u2019s before those arrive, and stay put as they come and go ($style)', (t) async {
      await start(t);
      app.settings.set('ui.style', style);
      t.view.devicePixelRatio = 3;
      t.view.physicalSize = const Size(1125, 2502);
      const window = MethodChannel('hon/window');
      final m = t.binding.defaultBinaryMessenger;
      m.setMockMethodCallHandler(window, (c) async => c.method == 'barRoom' ? [0, 99, 0, 68] : null);
      addTearDown(() => m.setMockMethodCallHandler(window, null));
      await t.pumpWidget(reader());
      await calm(t);
      await t.tapAt(middle);
      await t.pump(const Duration(milliseconds: 180));
      await t.pump();
      (Rect, Rect) places() => (t.getRect(find.byTooltip('Reader settings')), t.getRect(find.byIcon(Icons.play_arrow)));
      final first = places();
      expect(first.$1.top, greaterThanOrEqualTo(33));
      expect(first.$2.bottom, lessThan(834 - 22.6));
      t.view.padding = t.view.viewPadding = const FakeViewPadding(top: 99, bottom: 68);
      await calm(t);
      expect(places(), first);
      t.view.padding = t.view.viewPadding = FakeViewPadding.zero;
      await calm(t);
      expect(places(), first);
      await t.pumpWidget(const SizedBox());
    });
  }

  testWidgets('with Turn pages at once off, a side tap waits, and a double-tap there zooms', (t) async {
    await start(t);
    app.settings
      ..set('reader.fastTaps', false)
      ..set('reader.pageNumber', true);
    await t.pumpWidget(reader());
    await calm(t);
    await t.tapAt(const Offset(350, 417));
    await t.pump(const Duration(milliseconds: 100));
    expect(find.text('1 / 6'), findsOneWidget);
    await t.pump(const Duration(milliseconds: 200));
    await t.pump();
    expect(find.text('2 / 6'), findsOneWidget);
    await calm(t);
    await doubleTap(t, const Offset(350, 417));
    await calm(t);
    expect(drawn(t, 'ltr').scale, closeTo(2.5, .01));
    expect(find.text('2 / 6'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('zooming a chapter below another keeps the spot: the gap between them does not grow', (t) async {
    await start(t);
    final files = await end.pages(t);
    Future<Neighbour?> neighbours(Gallery g, int d) async =>
        d < 0 || g.key == end.second.key ? null : Neighbour(label: 'Chapter 0', load: () async => (gallery: end.second, pages: files));
    app.settings.pickMode(end.first, 'webtoon', tall: true);
    await t.pumpWidget(MaterialApp(home: ReaderScreen(end.first, pages: files, chapters: neighbours)));
    await end.load(t);
    // The second chapter's tall page (its #1), once it is around the middle of the screen.
    final tall = find.byKey(ValueKey('${end.second.key}#1-0'));
    for (var i = 0; i < 40 && (tall.evaluate().isEmpty || t.getRect(tall).top > 0); i++) {
      await t.drag(find.byType(ListView), const Offset(0, -500));
      await end.load(t);
    }
    double spot() => (middle.dy - t.getRect(tall).top) / t.getRect(tall).height;
    final before = spot();
    expect(before, inInclusiveRange(0, 1));
    await doubleTap(t, middle);
    await calm(t);
    expect(t.getRect(tall).width, closeTo(375 * 2.5, 1));
    expect(spot(), closeTo(before, .002));
    await t.pumpWidget(const SizedBox());
  });
}
