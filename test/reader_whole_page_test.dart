// Taps, Next and the wheel on pages that load: which way they go, and what of a page they show.
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/local_pages.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/reading_mode.dart';
import 'package:hon/ui/page_picture.dart';
import 'package:hon/ui/reader_screen.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'reading_mode_test.dart' show start;

Future<void> load(WidgetTester t) async {
  for (var i = 0; i < 8; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await t.pump(const Duration(milliseconds: 50));
  }
}

/// A reader on 375 × 834 (or [size]) with pages of [shapes].
Future<void> open(WidgetTester t, List<(int, int)> shapes, {Size? size, Map<String, Object> settings = const {}}) async {
  await start(t);
  if (size != null) t.view.physicalSize = size;
  late List<LocalPage> files;
  await t.runAsync(() async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.deleteSync(recursive: true));
    files = [for (final (i, (w, h)) in shapes.indexed) FilePage(File('${d.path}/$i.png')..writeAsBytesSync(img.encodePng(img.Image(width: w, height: h))))];
  });
  app.settings
    ..set('reader.pageNumber', true)
    ..set('reader.modeStrip', 'ltr');
  settings.forEach(app.settings.set);
  await t.pumpWidget(MaterialApp(home: ReaderScreen(Gallery(source: 'none', id: 'whole', title: 'Whole', pages: shapes.length), pages: files)));
  await load(t);
}

Offset at(WidgetTester t) {
  final m = t.widget<InteractiveViewer>(find.byType(InteractiveViewer).hitTestable().first).transformationController!.value.getTranslation();
  return Offset(m.x, m.y);
}

const page = (400, 568);
// As wide as the screen it is 375 × 1968.75, so 1134.75 of it is off an 834 high screen.
const tall = (400, 2100);

void main() {
  Future<void> tap(WidgetTester t, double x) async {
    await t.tapAt(Offset(x, 400));
    await t.pump(const Duration(milliseconds: 400));
  }

  testWidgets('right to left, a tap on the left goes on and one on the right goes back', (t) async {
    await open(t, [page, page, page], settings: {'reader.mode': 'rtl'});
    await tap(t, 20);
    expect(find.text('2 / 3'), findsOneWidget);
    await tap(t, 355);
    expect(find.text('1 / 3'), findsOneWidget);
    app.settings
      ..set('reader.tapLeft', 'next')
      ..set('reader.tapRight', 'prev');
    await tap(t, 20);
    expect(find.text('2 / 3'), findsOneWidget, reason: 'swapped by hand: not swapped back');
    app.settings
      ..set('reader.tapLeft', 'prev')
      ..set('reader.tapRight', 'next')
      ..set('reader.tapFlow', false);
    await tap(t, 20);
    expect(find.text('1 / 3'), findsOneWidget, reason: 'turned off: left is always back');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Next shows all of a tall page before turning it, and back opens the one before at its end', (t) async {
    await open(t, [tall, tall], settings: {'reader.fit': 'width'});
    Future<void> key(LogicalKeyboardKey k) async {
      await t.sendKeyEvent(k);
      await load(t);
    }

    expect(at(t).dy, 0);
    await key(LogicalKeyboardKey.arrowRight);
    expect(at(t).dy, closeTo(-708.9, .1), reason: '85 % of the screen');
    await key(LogicalKeyboardKey.arrowRight);
    expect(at(t).dy, closeTo(-1134.75, .1), reason: 'its end');
    expect(find.text('1 / 2'), findsOneWidget);
    await key(LogicalKeyboardKey.arrowRight);
    expect(find.text('2 / 2'), findsOneWidget);
    expect(at(t).dy, 0);
    await key(LogicalKeyboardKey.arrowLeft);
    expect(find.text('1 / 2'), findsOneWidget);
    expect(at(t).dy, closeTo(-1134.75, .1));
    app.settings.set('reader.wholePage', false);
    await key(LogicalKeyboardKey.arrowRight);
    await key(LogicalKeyboardKey.arrowLeft);
    expect(find.text('1 / 2'), findsOneWidget);
    await key(LogicalKeyboardKey.arrowRight);
    expect(find.text('2 / 2'), findsOneWidget, reason: 'turned off: one press a page');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('right to left, a page wider than the screen starts at its right side', (t) async {
    // 834 high it is 1668 wide: 1293 more than the screen.
    await open(t, [(1200, 600), page], settings: {'reader.fit': 'height', 'reader.mode': 'rtl'});
    expect(at(t).dx, closeTo(-1293, .1));
    for (var i = 0; i < 5; i++) {
      expect(find.text('1 / 2'), findsOneWidget);
      await tap(t, 20);
    }
    expect(at(t).dx, 0, reason: 'its left side, after 85 % of the screen five times');
    expect(find.text('1 / 2'), findsOneWidget);
    await tap(t, 20);
    expect(find.text('2 / 2'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the wheel moves down a tall page, and turns it only after a rest at its end', (t) async {
    await open(t, [tall, tall], settings: {'reader.fit': 'width', 'ui.layout': 'desktop'});
    final mouse = TestPointer(1, PointerDeviceKind.mouse);
    await t.sendEventToBinding(mouse.hover(const Offset(187, 400)));
    Future<void> wheel(double d) async {
      await t.sendEventToBinding(mouse.scroll(Offset(0, d)));
      await t.pump();
    }

    await wheel(100);
    expect(at(t).dy, -100);
    for (var i = 0; i < 14; i++) {
      await wheel(100);
    }
    expect(at(t).dy, closeTo(-1134.75, .1));
    expect(find.text('1 / 2'), findsOneWidget, reason: 'one fast turn of the wheel stops at the end');
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await wheel(100);
    await load(t);
    expect(find.text('2 / 2'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a title with its own Page fit and Two pages is drawn with them, whatever the settings say', (t) async {
    await open(t, [tall, tall]);
    expect(t.getSize(find.byType(PagePicture).first).height, 834);
    app.settings.setSeriesChoices(SeriesChoice.fit, {'none:whole': 'width'});
    await load(t);
    expect(t.getSize(find.byType(PagePicture).first).height, closeTo(1968.75, .1));
    app.settings.setSeriesChoices(SeriesChoice.fit, {'none:whole': null});

    await t.pumpWidget(const SizedBox());
    await open(t, [page, page, page], size: const Size(1200, 800), settings: {'reader.double': 'never'});
    app.settings.setSeriesChoices(SeriesChoice.pages, {'none:whole': 'always'});
    await load(t);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await load(t);
    expect(find.byType(PagePicture).hitTestable(), findsNWidgets(2));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('two pages side by side: a wide drawing has the screen to itself', (t) async {
    await open(t, [page, page, (1200, 800), page, page], size: const Size(1200, 800), settings: {'reader.double': 'always'});
    Future<void> next() async {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await load(t);
    }

    double drawn() => t.widgetList<PagePicture>(find.byType(PagePicture).hitTestable()).length.toDouble();
    expect(drawn(), 1, reason: 'the first page alone');
    await next();
    expect(drawn(), 1, reason: 'page 2, with a drawing after it');
    await next();
    expect(find.text('3 / 5'), findsOneWidget);
    expect(t.getSize(find.byType(PagePicture).hitTestable()), const Size(1200, 800));
    await next();
    expect(drawn(), 2, reason: 'pages 4 and 5');
    await t.pumpWidget(const SizedBox());
  });

  for (final mode in ['ltr', 'rtl']) {
    testWidgets('two pages side by side touch in the middle of a wide window ($mode)', (t) async {
      await open(t, [page, (400, 700)], size: const Size(1800, 800),
          settings: {'reader.double': 'always', 'reader.coverAlone': false, 'reader.mode': mode, 'reader.background': 0xFFFFFFFF, 'reader.pageNumber': false});
      late Uint8List row;
      await t.runAsync(() async {
        final view = t.binding.renderViews.single;
        final shot = await (view.debugLayer! as OffsetLayer).toImage(const Rect.fromLTWH(0, 400, 1800, 1));
        row = (await shot.toByteData())!.buffer.asUint8List();
      });
      final dark = [for (var x = 0; x < 1800; x++) if (row[x * 4] < 40) x];
      // 800 high, they are 563.4 and 457.1 wide.
      final (left, right) = mode == 'ltr' ? (563, 457) : (457, 563);
      expect(dark.first, closeTo(900 - left, 1));
      expect(dark.last, closeTo(900 + right - 1, 1));
      expect(dark.length, dark.last - dark.first + 1, reason: 'no gap');
      await t.pumpWidget(const SizedBox());
    });
  }
}
