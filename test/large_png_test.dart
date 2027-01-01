// A PNG cover far larger than it's drawn, shrunk while it's read.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/images.dart';
import 'package:hon/ui/widgets.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

/// Red on top, blue below, half see-through.
Uint8List _png(int width, int height) {
  final p = img.Image(width: width, height: height, numChannels: 4);
  for (final at in p) {
    at.y < height ~/ 2 ? at.setRgba(200, 0, 0, 255) : at.setRgba(0, 0, 200, 128);
  }
  return img.encodePng(p, level: 1);
}

ui.TargetImageSize _to(int width, int height) => ui.TargetImageSize(width: width, height: height);

Future<ui.Image?> _shrunk(Uint8List file, int width, int height) async {
  final codec = await decodeShrunk(await imageBuffer(file), (_, _) => _to(width, height));
  return codec == null ? null : (await codec.getNextFrame()).image;
}

Future<List<int>> _pixel(ui.Image image, int x, int y) async {
  final d = (await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba))!;
  return [for (var i = 0; i < 4; i++) d.getUint8((y * image.width + x) * 4 + i)];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final large = _png(1200, 1800);

  test('a large PNG comes at the size asked for, in its colors', () async {
    final image = (await _shrunk(large, 200, 300))!;
    expect((image.width, image.height), (200, 300));
    expect(await _pixel(image, 100, 20), [200, 0, 0, 255]);
    final [r, g, b, a] = await _pixel(image, 100, 280);
    expect([r, g, a], [0, 0, 128]);
    expect(b, closeTo(200, 1));
  });

  test('one needed at more than half its width, a smaller one and other formats are left to Flutter', () async {
    expect(await _shrunk(large, 700, 1050), isNull);
    expect(await _shrunk(_png(800, 1200), 100, 150), isNull);
    expect(await _shrunk(img.encodeJpg(img.Image(width: 1200, height: 1800)), 200, 300), isNull);
  });

  test('a broken one is left to Flutter, with its buffer still to read', () async {
    final buffer = await imageBuffer(large.sublist(0, large.length ~/ 2));
    expect(await decodeShrunk(buffer, (_, _) => _to(200, 300)), isNull);
    expect(buffer.debugDisposed, isFalse);
  });

  group('drawn', () {
    late File file;
    setUp(() => file = File('${Directory.systemTemp.createTempSync('hon-png').path}/cover.png')..writeAsBytesSync(large));
    tearDown(() => file.parent.deleteSync(recursive: true));

    Future<(ui.Image, bool)> load(BoxImage cover) async {
      var byFlutter = false;
      final key = await cover.obtainKey(ImageConfiguration.empty);
      final done = cover.loadImage(key, (buffer, {getTargetSize}) {
        byFlutter = true;
        return decodeImageBuffer(buffer, getTargetSize: getTargetSize);
      });
      final image = await Future<ui.Image>(() {
        final c = ValueNotifier<ui.Image?>(null);
        done.addListener(ImageStreamListener((i, _) => c.value = i.image));
        return Future.doWhile(() async {
          await Future<void>.delayed(const Duration(milliseconds: 5));
          return c.value == null;
        }).then((_) => c.value!);
      });
      return (image, byFlutter);
    }

    test('a cover never reaches Flutter whole', () async {
      final (image, byFlutter) = await load(BoxImage(FileImage(file), width: 200, height: 300, fit: BoxFit.cover));
      expect((image.width, image.height, byFlutter), (200, 300, false));
    });

    test('a page of the reader does, as before', () async {
      final (image, byFlutter) = await load(BoxImage(FileImage(file), width: 200, height: 300, fit: BoxFit.cover, page: true));
      expect((image.width, image.height, byFlutter), (200, 300, true));
    });
  });
}
