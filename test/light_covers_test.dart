import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/ui/widgets.dart';
import 'package:material_ui/material_ui.dart';

/// A cover whose file is 800 × 1200, drawn in a box of 400 × 600.
late Uint8List _png;

Future<void> _draw() async {
  final r = ui.PictureRecorder();
  Canvas(r).drawRect(const Rect.fromLTWH(0, 0, 800, 1200), Paint()..color = const Color(0xff336699));
  _png = (await (await r.endRecording().toImage(800, 1200)).toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
}

class _File extends ImageProvider<_File> {
  const _File(this.n);
  final int n;
  @override
  Future<_File> obtainKey(ImageConfiguration c) => SynchronousFuture(this);
  @override
  bool operator ==(Object other) => other is _File && other.n == n;
  @override
  int get hashCode => n;
  @override
  ImageStreamCompleter loadImage(_File key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(() async {
        final codec = await decode(await ui.ImmutableBuffer.fromUint8List(_png));
        return ImageInfo(image: (await codec.getNextFrame()).image);
      }());
}

BoxImage _cover(int n) => BoxImage(_File(n), width: 400, height: 600, fit: BoxFit.cover);

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 12; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await t.pump(const Duration(milliseconds: 50));
  }
}

int? _width(WidgetTester t, int n) => t
    .widget<RawImage>(find.descendant(of: find.byKey(ValueKey(n), skipOffstage: false), matching: find.byType(RawImage, skipOffstage: false)))
    .image
    ?.width;

Future<void> _list(WidgetTester t) async {
  await t.pumpWidget(MaterialApp(
    home: ListView.builder(
      itemExtent: 200,
      itemCount: 60,
      itemBuilder: (_, n) => CoverImage(_cover(n), key: ValueKey(n), fit: BoxFit.cover),
    ),
  ));
  await _settle(t);
}

void main() {
  setUp(() {
    final was = lightCovers;
    lightCovers = true;
    addTearDown(() => lightCovers = was);
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
  });

  testWidgets('covers on a page that stands still are sharp at once', (t) async {
    await t.runAsync(_draw);
    await _list(t);
    expect(_width(t, 0), 400);
  });

  testWidgets('covers that come in while it scrolls are light, and those in sight sharpen once it rests', (t) async {
    await t.runAsync(_draw);
    await _list(t);
    final finger = await t.startGesture(const Offset(400, 500));
    for (var i = 0; i < 20; i++) {
      await finger.moveBy(const Offset(0, -100));
      await t.pump(const Duration(milliseconds: 16));
    }
    await _settle(t);
    final top = (t.state<ScrollableState>(find.byType(Scrollable)).position.pixels / 200).ceil();
    expect(_width(t, top), 256);

    await finger.up();
    await _settle(t);
    await _settle(t);
    expect(_width(t, top), 400);
    expect(_width(t, top + 3), 256, reason: 'below the screen');

    final cache = PaintingBinding.instance.imageCache;
    final sharp = await _cover(top).obtainKey(ImageConfiguration.empty), light = await _cover(top).asLight().obtainKey(ImageConfiguration.empty);
    expect(cache.statusForKey(sharp).keepAlive, isFalse);
    expect(cache.statusForKey(light).keepAlive, isTrue);
  });

  testWidgets('covers of a page left before they sharpened do so once it is back', (t) async {
    await t.runAsync(_draw);
    final shown = ValueNotifier(true);
    addTearDown(shown.dispose);
    await t.pumpWidget(MaterialApp(
      home: ValueListenableBuilder(
        valueListenable: shown,
        builder: (_, on, list) => TickerMode(enabled: on, child: list!),
        child: ListView.builder(
          itemExtent: 200,
          itemCount: 60,
          itemBuilder: (_, n) => CoverImage(_cover(n), key: ValueKey(n), fit: BoxFit.cover),
        ),
      ),
    ));
    await _settle(t);
    final finger = await t.startGesture(const Offset(400, 500));
    for (var i = 0; i < 20; i++) {
      await finger.moveBy(const Offset(0, -100));
      await t.pump(const Duration(milliseconds: 16));
    }
    await _settle(t);
    final top = (t.state<ScrollableState>(find.byType(Scrollable)).position.pixels / 200).ceil();
    await finger.up();
    shown.value = false;
    await _settle(t);
    expect(_width(t, top), 256);

    shown.value = true;
    await _settle(t);
    await _settle(t);
    expect(_width(t, top), 400);
  });

  testWidgets('a cover is left light when the page moves on before it has sharpened', (t) async {
    await t.runAsync(_draw);
    await _list(t);
    final finger = await t.startGesture(const Offset(400, 500));
    for (var i = 0; i < 20; i++) {
      await finger.moveBy(const Offset(0, -100));
      await t.pump(const Duration(milliseconds: 16));
    }
    await _settle(t);
    final top = (t.state<ScrollableState>(find.byType(Scrollable)).position.pixels / 200).ceil();
    await finger.up();
    await t.pump(const Duration(milliseconds: 100));
    final again = await t.startGesture(const Offset(400, 300));
    await again.moveBy(const Offset(0, -30));
    await _settle(t);
    expect(_width(t, top), 256);
    await again.up();
    await _settle(t);
  });

  test('a light cover keeps its shape, and a small file is left as it is', () async {
    await _draw();
    TestWidgetsFlutterBinding.ensureInitialized();
    fileSizes[const _File(1)] = const Size(800, 1200);
    fileSizes[const _File(2)] = const Size(200, 300);
    expect(_cover(1).asLight().isSmaller, isTrue);
    expect(_cover(2).asLight().isSmaller, isFalse);
    expect(_cover(1).isSmaller, isFalse);
  });
}
