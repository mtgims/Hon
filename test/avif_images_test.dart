import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:avif/avif.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/images.dart';
import 'package:hon/core/local_pages.dart';
import 'package:hon/ui/widgets.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  final avif = File('packages/avif/test/images/grad_10bit.avif').readAsBytesSync();

  Future<ui.Image> first(ui.Codec c) async => (await c.getNextFrame()).image;

  testWidgets('AVIF pages decode with libavif, at the size asked for', (t) async {
    if (!avifBuilt) return;
    await t.runAsync(() async {
      // What Flutter alone does with them there (Apple's own decoder takes them).
      if (!Platform.isMacOS) await expectLater(ui.instantiateImageCodec(avif), throwsA(anything));

      final full = await first(await decodeImageBuffer(await imageBuffer(avif)));
      expect((full.width, full.height), (120, 80));
      final px = (await full.toByteData())!;
      expect(px.getUint8(0), greaterThan(230)); // white at the top of the gradient

      final small = await first(await decodeImageBuffer(await imageBuffer(avif),
          getTargetSize: (w, h) => ui.TargetImageSize(width: w ~/ 4)));
      expect((small.width, small.height), (30, 20));
    });
  });

  testWidgets('a downloaded .avif page decodes at its box size, as covers ask', (t) async {
    if (!avifBuilt) return;
    final page = File('packages/avif/test/images/grad_10bit.avif');
    final provider = pageImage(FilePage(page));
    expect(provider, isA<AvifFileImage>());
    final box = BoxImage(provider, width: 60, height: 60, fit: BoxFit.cover);
    final image = await t.runAsync(() async {
      final done = Completer<ui.Image>();
      // The app's binding hands this decoder to every provider.
      // ignore: invalid_use_of_protected_member
      box.loadImage(await box.obtainKey(ImageConfiguration.empty), decodeImageBuffer).addListener(
          ImageStreamListener((i, _) => done.complete(i.image), onError: (e, _) => done.completeError(e)));
      return done.future;
    });
    expect((image!.width, image.height), (90, 60)); // cover: fills 60×60, keeps 3:2
  });

  group('pixels handed to Flutter', () {
    var opened = 0;
    setUp(() => opened = 0);
    tearDown(() {
      avifViaFile = true;
      avifFilePath = (f) => f.path;
    });

    testWidgets('go through an in-memory file, which Flutter copies off the UI thread', (t) async {
      if (!avifBuilt) return;
      avifFilePath = (f) {
        opened++;
        return f.path;
      };
      await t.runAsync(() async {
        final image = await first(await decodeImageBuffer(await imageBuffer(avif)));
        expect((image.width, image.height), (120, 80));
        expect((await image.toByteData())!.getUint8(0), greaterThan(230));
      });
      expect(opened, 1);
      expect(avifViaFile, isTrue);
    });

    testWidgets('come the old way when that file can\'t be opened, and from then on', (t) async {
      if (!avifBuilt) return;
      avifFilePath = (f) {
        opened++;
        return '/nonexistent/hon_avif';
      };
      await t.runAsync(() async {
        for (var i = 0; i < 2; i++) {
          final image = await first(await decodeImageBuffer(await imageBuffer(avif)));
          expect((image.width, image.height), (120, 80));
        }
      });
      expect(opened, 1);
      expect(avifViaFile, isFalse);
    });
  });

  testWidgets('other images still go to Flutter', (t) async {
    await t.runAsync(() async {
      final png = await (await _onePixel()).toByteData(format: ui.ImageByteFormat.png);
      final image = await first(await decodeImageBuffer(await imageBuffer(png!.buffer.asUint8List())));
      expect((image.width, image.height), (1, 1));
      await expectLater(decodeImageBuffer(await imageBuffer(avif.sublist(0, 40))), throwsA(anything));
    });
  });
}

Future<ui.Image> _onePixel() {
  final r = ui.PictureRecorder();
  ui.Canvas(r).drawRect(const ui.Rect.fromLTWH(0, 0, 1, 1), ui.Paint()..color = const ui.Color(0xFF00FF00));
  return r.endRecording().toImage(1, 1);
}
