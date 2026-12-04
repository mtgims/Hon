import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/library.dart';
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

  testWidgets('a page inside a CBZ is decoded from the archive, sized for its box', (t) async {
    await t.runAsync(() async {
      final d = await Directory.systemTemp.createTemp();
      addTearDown(() => d.delete(recursive: true));
      final src = '${d.path}/a.cbz';
      File(src).writeAsBytesSync(ZipEncoder().encode(Archive()
        ..add(ArchiveFile.bytes('1.png', (await png(600, 1800)).bytes))
        ..add(ArchiveFile.bytes('2.png', [1, 2, 3]))));
      final pages = archivePages(src);
      expect(pageImage(pages[0]), isA<ZipPageImage>());
      expect(await decoded(BoxImage(pageImage(pages[0]), width: 300, height: 300, fit: BoxFit.contain)), const Size(100, 300));
      await expectLater(decoded(pageImage(pages[1])), throwsA(anything), reason: 'not an image: an error, not a hang');
      expect(pageImage(FilePage(File(src))), isA<FileImage>());
    });
  });
}
