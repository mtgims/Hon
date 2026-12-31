// What a page's picture puts on the screen.
import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/ui/page_picture.dart';
import 'package:hon/ui/reader_page.dart' show ReaderPageImage;
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'reading_mode_test.dart' show start;

const red = 0xFFFF0000, green = 0xFF00FF00, blue = 0xFF0000FF, white = 0xFFFFFFFF, none = 0x00000000;

/// [colors], a row after the other, each a square of ten pixels.
Future<ui.Image> squares(List<List<int>> colors) {
  final w = colors.first.length * 10, h = colors.length * 10, px = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final c = colors[y ~/ 10][x ~/ 10];
      px.setAll((y * w + x) * 4, [c >> 16 & 255, c >> 8 & 255, c & 255, c >> 24 & 255]);
    }
  }
  final done = Completer<ui.Image>();
  ui.decodeImageFromPixels(px, w, h, ui.PixelFormat.rgba8888, done.complete);
  return done.future;
}

const _key = ValueKey('box');

/// The colours at [at] of [child] drawn in a box of [size].
Future<List<int>> colorsOf(WidgetTester t, Widget child, Size size, List<Offset> at) async {
  await t.pumpWidget(Center(child: RepaintBoundary(key: _key, child: SizedBox.fromSize(size: size, child: child))));
  final box = t.renderObject<RenderRepaintBoundary>(find.byKey(_key));
  return (await t.runAsync(() async {
    final image = await box.toImage(), px = (await image.toByteData())!;
    int color(Offset o) {
      final i = (o.dy.toInt() * image.width + o.dx.toInt()) * 4;
      return px.getUint8(i + 3) << 24 | px.getUint8(i) << 16 | px.getUint8(i + 1) << 8 | px.getUint8(i + 2);
    }

    final out = [for (final o in at) color(o)];
    image.dispose();
    return out;
  }))!;
}

void main() {
  testWidgets('it fits its box from the side it is aligned to, or fills it', (t) async {
    final page = (await t.runAsync(() => squares([[red, green], [blue, white]])))!;
    addTearDown(page.dispose);
    // 100 x 100 in a box twice as wide.
    const box = Size(200, 100), at = [Offset(25, 25), Offset(75, 25), Offset(125, 25), Offset(175, 75)];
    expect(await colorsOf(t, PagePicture(page, fit: BoxFit.contain, alignment: Alignment.centerLeft), box, at), [red, green, none, none]);
    expect(await colorsOf(t, PagePicture(page, fit: BoxFit.contain, alignment: Alignment.centerRight), box, at), [none, none, red, white]);
    expect(await colorsOf(t, PagePicture(page, fit: BoxFit.fill), box, at), [red, red, green, white]);
  });

  testWidgets('it keeps the picture it shows while it is on screen, and lets it go after', (t) async {
    final first = (await t.runAsync(() => squares([[red]])))!, second = (await t.runAsync(() => squares([[green]])))!;
    const box = Size(50, 50), middle = [Offset(25, 25)];
    expect(await colorsOf(t, PagePicture(first, fit: BoxFit.fill), box, middle), [red]);
    expect(await colorsOf(t, PagePicture(second, fit: BoxFit.fill), box, middle), [green]);
    expect(first.debugGetOpenHandleStackTraces(), hasLength(1), reason: "only the test's own is left");
    await t.pumpWidget(const SizedBox());
    expect(second.debugGetOpenHandleStackTraces(), hasLength(1));
    first.dispose();
    second.dispose();
  });

  testWidgets('a moving page stands still while hidden or with the system\'s animations off, and moves otherwise', (t) async {
    await start(t);
    img.Image frame(int r, int g) => img.fill(img.Image(width: 10, height: 10, frameDuration: 100), color: img.ColorRgb8(r, g, 0));
    final gif = MemoryImage(img.encodeGif(frame(255, 0)..addFrame(frame(0, 255))));
    Future<Set<ui.Image>> shown({bool still = false, bool hidden = false}) async {
      Future<void> show(bool enabled) => t.pumpWidget(MaterialApp(
          home: MediaQuery(
              data: MediaQueryData(size: const Size(800, 600), disableAnimations: still),
              child: TickerMode(
                  enabled: enabled,
                  child: ReaderPageImage(
                      provider: gif, ready: true, fit: BoxFit.contain, label: '1', onSize: (_) {}, onFailed: () {}, onRetry: () {}, onElsewhere: (_) {})))));
      await show(true);
      final pictures = <ui.Image>[];
      Future<void> frames() async {
        for (var i = 0; i < 12; i++) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
          await t.pump(const Duration(milliseconds: 60));
          for (final p in t.widgetList<PagePicture>(find.byType(PagePicture))) {
            if (!pictures.any((had) => had.isCloneOf(p.image))) pictures.add(p.image);
          }
        }
      }

      while (find.byType(PagePicture).evaluate().isEmpty) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
        await t.pump();
      }
      if (hidden) await show(false);
      await frames();
      await t.pumpWidget(const SizedBox());
      return pictures.toSet();
    }

    expect(await shown(), hasLength(greaterThan(1)));
    expect(await shown(still: true), hasLength(1));
    expect(await shown(hidden: true), hasLength(1));
  });
}
