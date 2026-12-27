import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/local_pages.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/ui/reader_screen.dart';
import 'package:hon/ui/kit/kit.dart' show Spinner;
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

Future<List<LocalPage>> pages(WidgetTester t, List<(int, int)> sizes) async {
  late List<LocalPage> files;
  await t.runAsync(() async {
    final d = await Directory.systemTemp.createTemp();
    addTearDown(() => d.deleteSync(recursive: true));
    app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
    files = [
      for (final (i, (w, h)) in sizes.indexed) FilePage(await File('${d.path}/$i.png').writeAsBytes(img.encodePng(img.Image(width: w, height: h)))),
    ];
  });
  app.settings
    ..set('theme.animations', false)
    ..set('reader.pageNumber', true)
    ..set('reader.double', 'never')
    ..set('reader.modeStrip', 'ltr');
  return files;
}

Future<void> load(WidgetTester t) async {
  for (var i = 0; i < 10; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await t.pump();
  }
}

int shownWidth(WidgetTester t) => t.widget<RawImage>(find.byType(RawImage).first).image!.width;

void main() {
  testWidgets('pages preloaded ahead stay decoded when the image cache is emptied', (t) async {
    t.view
      ..physicalSize = const Size(400, 800)
      ..devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final files = await pages(t, [for (var i = 0; i < 6; i++) (400, 600)]);
    app.settings.set('reader.preload', 3);
    await t.pumpWidget(MaterialApp(home: ReaderScreen(Gallery(source: 'local', id: 'x', title: 'X', pages: 6), pages: files)));
    await load(t);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await load(t);
    // Covers loading elsewhere push older pictures out of the cache; here, all at once.
    imageCache.clear();
    expect(imageCache.liveImageCount, greaterThanOrEqualTo(4), reason: 'the page shown and the 3 after it');
    await t.pumpWidget(const SizedBox());
    await load(t);
    expect(imageCache.liveImageCount, 1, reason: 'let go when the reader closes, but for the page it closed on');
  });

  testWidgets('going back, each page is there as it comes in, with its strip', (t) async {
    t.view
      ..physicalSize = const Size(400, 800)
      ..devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final files = await pages(t, [for (var i = 0; i < 12; i++) (400, i.isOdd ? 40 : 600)]);
    app.settings
      ..set('reader.preload', 3)
      ..set('theme.animations', false);
    await t.pumpWidget(MaterialApp(home: ReaderScreen(Gallery(source: 'local', id: 'x', title: 'X', pages: 12), pages: files)));
    await load(t);
    for (var i = 0; i < 4; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await load(t);
    }
    for (final shown in ['7 / 12', '5 / 12', '3 / 12', '1 / 12', '3 / 12']) {
      // Only what the reader holds is left.
      imageCache.clear();
      await t.sendKeyEvent(shown == '3 / 12' && find.text('1 / 12').evaluate().isNotEmpty ? LogicalKeyboardKey.arrowRight : LogicalKeyboardKey.arrowLeft);
      await t.pump();
      await t.pump();
      expect(find.text(shown), findsOneWidget);
      expect(find.byType(Spinner), findsNothing, reason: 'at $shown');
      expect([for (final p in t.widgetList<RawImage>(find.byType(RawImage))) p.image], everyElement(isNotNull), reason: 'at $shown');
      await load(t);
    }
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a page bigger than the screen decodes to it; zoomed in or at Original size, in full', (t) async {
    t.view
      ..physicalSize = const Size(400, 800)
      ..devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final files = await pages(t, [(1200, 1800), (1200, 1800)]);
    await t.pumpWidget(MaterialApp(home: ReaderScreen(Gallery(source: 'local', id: 'x', title: 'X', pages: 2), pages: files)));
    await load(t);
    expect(shownWidth(t), lessThanOrEqualTo(512), reason: 'about the 400 px the page is drawn at');

    t.widget<InteractiveViewer>(find.byType(InteractiveViewer).first).transformationController!.value = Matrix4.diagonal3Values(2, 2, 1);
    await t.pump();
    expect(find.byType(Spinner), findsNothing, reason: 'the page stays while its sharp copy loads');
    expect(find.byType(RawImage), findsWidgets);
    await load(t);
    expect(shownWidth(t), 1200, reason: 'zoomed in, the page is sharp');

    t.widget<InteractiveViewer>(find.byType(InteractiveViewer).first).transformationController!.value = Matrix4.identity();
    await load(t);
    expect(shownWidth(t), lessThanOrEqualTo(512));

    app.settings.set('reader.fit', 'none');
    await load(t);
    expect(shownWidth(t), 1200);
    await t.pumpWidget(const SizedBox());
  });

  // In landscape the page is shrunk to the screen's height and its strip to its width, so their
  // decoded widths differ; they join by the files' sizes.
  testWidgets('a page and its strip join by their real sizes, whatever the screen shrinks them to', (t) async {
    t.view
      ..physicalSize = const Size(800, 400)
      ..devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final files = await pages(t, [(1133, 1500), (1133, 100), (1133, 1500), (1133, 100)]);
    await t.pumpWidget(MaterialApp(home: ReaderScreen(Gallery(source: 'local', id: 'x', title: 'X', pages: 4), pages: files)));
    await load(t);
    expect(shownWidth(t), lessThan(1133), reason: 'decoded smaller than the file');
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await load(t);
    expect(find.text('3 / 4'), findsOneWidget, reason: 'the strip came with page 1');
    await t.pumpWidget(const SizedBox());
  });
}
