// Zoom in page modes with fits that make a page taller than the screen, on pages that load.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/local_pages.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/ui/page_picture.dart';
import 'package:hon/ui/reader_screen.dart';
import 'package:material_ui/material_ui.dart';

late List<FilePage> pages;

Future<void> boot(WidgetTester t, {Size size = const Size(375, 834), String? layout}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.runAsync(() async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.existsSync() ? d.deleteSync(recursive: true) : null);
    app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
    pages = [];
    for (var i = 0; i < 3; i++) {
      // 400 × 1400: three and a half times as tall as wide, like a long manga page.
      final r = ui.PictureRecorder();
      Canvas(r).drawColor(Color(0xFF203040 + i * 0x101010), BlendMode.src);
      final png = await (await r.endRecording().toImage(400, 1400)).toByteData(format: ui.ImageByteFormat.png);
      pages.add(FilePage(File('${d.path}/p$i.png')..writeAsBytesSync(png!.buffer.asUint8List())));
    }
  });
  app.settings
    ..set('reader.pageNumber', true)
    ..set('reader.fit', 'width')
    ..set('reader.modeStrip', 'ltr') // so a tall first page doesn't count as manhwa
    ..set('ui.layout', layout ?? app.settings.s('ui.layout'));
  await t.pumpWidget(MaterialApp(home: ReaderScreen(Gallery(source: 'none', id: '1', title: 'Tall', pages: 3), pages: pages)));
  bool drawn() => find.byType(PagePicture).evaluate().isNotEmpty;
  for (var i = 0; i < 400 && !drawn(); i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
    await t.pump(const Duration(milliseconds: 25));
  }
  expect(drawn(), isTrue, reason: 'the page loaded');
  await t.pump(const Duration(milliseconds: 300));
}

TransformationController zoom(WidgetTester t) =>
    t.widget<InteractiveViewer>(find.byType(InteractiveViewer).first).transformationController!;

Future<void> calm(WidgetTester t) async {
  for (var i = 0; i < 10; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  testWidgets('fit width: one finger moves down a tall page, a swipe turns it', (t) async {
    await boot(t);
    expect(zoom(t).value.getTranslation().y, 0);
    final f = await t.startGesture(const Offset(187, 600));
    for (var i = 0; i < 20; i++) {
      await f.moveBy(const Offset(0, -20));
      await t.pump(const Duration(milliseconds: 16));
    }
    await f.up();
    await calm(t);
    expect(zoom(t).value.getTranslation().y, lessThan(-300));
    expect(zoom(t).value.getMaxScaleOnAxis(), closeTo(1, .01));
    expect(find.text('1 / 3'), findsOneWidget);
    await t.flingFrom(const Offset(300, 400), const Offset(-250, 0), 1500);
    await calm(t);
    expect(find.text('2 / 3'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('fit width: a pinch whose first finger drifts zooms where the fingers are, and never scrolls away', (t) async {
    await boot(t);
    final c = zoom(t);
    // Thumb lands and slides a little before the index finger arrives, as hands do.
    final thumb = await t.startGesture(const Offset(150, 500), pointer: 7);
    await t.pump(const Duration(milliseconds: 16));
    for (var i = 0; i < 3; i++) {
      await thumb.moveBy(const Offset(0, -8));
      await t.pump(const Duration(milliseconds: 16));
    }
    final index = await t.startGesture(const Offset(220, 420), pointer: 8);
    await t.pump(const Duration(milliseconds: 16));
    final focal = const Offset(150, 476) / 2 + const Offset(220, 420) / 2;
    final under = c.toScene(focal);
    for (var i = 1; i <= 12; i++) {
      await index.moveTo(Offset(220 + 10.0 * i, 420 - 10.0 * i));
      await t.pump(const Duration(milliseconds: 16));
    }
    final end = const Offset(150, 476) / 2 + const Offset(340, 300) / 2;
    final now = c.toScene(end);
    await index.up();
    await thumb.up();
    await calm(t);
    expect(c.value.getMaxScaleOnAxis(), greaterThan(1.5));
    expect((now - under).distance, lessThan(12)); // the same spot stays between the fingers
    expect(find.text('1 / 3'), findsOneWidget);

    // Double-tap goes back to the page's width, the same spot still there.
    final p = c.toScene(const Offset(187, 400));
    await t.pump(const Duration(seconds: 1));
    await t.tapAt(const Offset(187, 400));
    await t.pump(const Duration(milliseconds: 80));
    await t.tapAt(const Offset(187, 400));
    await calm(t);
    expect(c.value.getMaxScaleOnAxis(), closeTo(1, .01));
    expect((c.toScene(const Offset(187, 400)) - p).dy.abs(), lessThan(2));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('on desktop the bar has zoom buttons that zoom the page in and out', (t) async {
    await boot(t, size: const Size(1280, 800), layout: 'desktop');
    if (find.byTooltip('Zoom in').evaluate().isEmpty) {
      await t.tapAt(const Offset(640, 400));
      await calm(t);
    }
    await t.tap(find.byTooltip('Zoom in'));
    await calm(t);
    expect(zoom(t).value.getMaxScaleOnAxis(), closeTo(1.25, .01));
    await t.tap(find.byTooltip('Zoom out'));
    await calm(t);
    expect(zoom(t).value.getMaxScaleOnAxis(), closeTo(1, .01));

    app.settings.set('reader.zoomButtons', false);
    await calm(t);
    expect(find.byTooltip('Zoom in'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('the touch layout has no zoom buttons: fingers pinch', (t) async {
    await boot(t, layout: 'touch');
    await t.tapAt(const Offset(187, 417));
    await calm(t);
    expect(find.byTooltip('Reader settings'), findsOneWidget, reason: 'the bars are shown');
    expect(find.byTooltip('Zoom in'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });
}
