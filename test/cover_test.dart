import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/ui/widgets.dart';
import 'package:material_ui/material_ui.dart';

Future<MemoryImage> png(int w, int h) async {
  final r = ui.PictureRecorder();
  Canvas(r).drawRect(Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()), Paint()..color = const Color(0xff336699));
  final img = await r.endRecording().toImage(w, h);
  final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
  return MemoryImage(bytes!.buffer.asUint8List());
}

Future<Size> decoded(ImageProvider p) async {
  final done = Completer<Size>();
  p.resolve(ImageConfiguration.empty).addListener(ImageStreamListener(
      (i, _) => done.complete(Size(i.image.width.toDouble(), i.image.height.toDouble())),
      onError: (e, _) => done.completeError(e)));
  return done.future;
}

void main() {
  testWidgets('covers are decoded big enough for the box they fill', (t) async {
    await t.runAsync(() async {
      // A wide cover cropped into a tall box must keep the box's height.
      final wide = await png(1000, 250);
      expect(await decoded(BoxImage(wide, width: 200, height: 300, fit: BoxFit.cover)), const Size(1000, 250),
          reason: 'never larger than the file');
      expect(await decoded(BoxImage(wide, width: 200, height: 100, fit: BoxFit.cover)), const Size(400, 100));
      expect(await decoded(BoxImage(wide, width: 200, height: 300, fit: BoxFit.contain)), const Size(200, 50));

      final tall = await png(600, 1800);
      expect(await decoded(BoxImage(tall, width: 300, height: 300, fit: BoxFit.cover)), const Size(300, 900));
      expect(await decoded(BoxImage(tall, width: 300, height: 300, fit: BoxFit.contain)), const Size(100, 300));
    });
  });
}
