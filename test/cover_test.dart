import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:archive/archive_io.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/local_pages.dart';
import 'package:hon/platform/binding.dart';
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

/// Gives the pictures it was handed, in order, one per load; a picture not handed yet keeps its
/// load waiting.
class _Pictures extends ImageProvider<_Pictures> {
  final loads = <Completer<ImageInfo>>[];

  @override
  Future<_Pictures> obtainKey(ImageConfiguration c) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(_Pictures key, ImageDecoderCallback decode) {
    final c = Completer<ImageInfo>();
    loads.add(c);
    return OneFrameImageStreamCompleter(c.future);
  }
}

ui.Image? drawn(WidgetTester t) => t.widgetList<RawImage>(find.byType(RawImage)).map((r) => r.image).nonNulls.firstOrNull;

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

  testWidgets('a long page the reader decoded leaves the covers decoded', (t) async {
    final cache = HonImageCache();
    Future<void> put(Object key, int w, int h) async {
      final image = (await t.runAsync(() => createTestImage(width: w, height: h, cache: false)))!;
      cache.putIfAbsent(key, () => OneFrameImageStreamCompleter(SynchronousFuture(ImageInfo(image: image))));
    }

    final covers = [for (var i = 0; i < 40; i++) BoxImageKey('cover $i', 384, 576, BoxFit.cover)];
    for (final k in covers) {
      await put(k, 384, 576);
    }
    // One strip of a webtoon, 1080 px wide and 10000 tall: 41 MB decoded.
    await put(const BoxImageKey('page', 1152, 1 << 20, BoxFit.contain, page: true), 1080, 10000);
    expect([for (final k in covers) cache.containsKey(k)], everyElement(isTrue));
  });

  testWidgets("a computer's reader keeps the long pages it passed until it closes", (t) async {
    final cache = HonImageCache()..reading = true;
    final keys = [for (var i = 0; i < 4; i++) BoxImageKey('page $i', 1152, 1 << 20, BoxFit.contain, page: true)];
    for (final k in keys) {
      final image = (await t.runAsync(() => createTestImage(width: 1080, height: 10000, cache: false)))!;
      cache.putIfAbsent(k, () => OneFrameImageStreamCompleter(SynchronousFuture(ImageInfo(image: image))));
    }
    expect([for (final k in keys) cache.containsKey(k)], everyElement(isTrue));
    cache.reading = false;
    expect([for (final k in keys) cache.containsKey(k)], everyElement(isFalse));
  }, skip: Platform.isAndroid || Platform.isIOS);

  testWidgets('a cover shows a size of it already decoded while its new size decodes', (t) async {
    final pictures = _Pictures();
    final small = (await t.runAsync(() => createTestImage(width: 64, height: 96, cache: false)))!;
    final big = (await t.runAsync(() => createTestImage(width: 512, height: 768, cache: false)))!;
    Widget cover(int w, int h) => Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
            child: SizedBox(width: 100, height: 150, child: CoverImage(BoxImage(pictures, width: w, height: h, fit: BoxFit.cover), fit: BoxFit.cover))));

    await t.pumpWidget(cover(64, 96));
    pictures.loads.single.complete(ImageInfo(image: small));
    await t.pump();
    await t.pump();
    expect(drawn(t)?.isCloneOf(small), isTrue);

    await t.pumpWidget(cover(512, 768));
    expect(pictures.loads, hasLength(2));
    expect(drawn(t)?.isCloneOf(small), isTrue, reason: 'the list\'s smaller one, until the page\'s bigger one is decoded');

    pictures.loads.last.complete(ImageInfo(image: big));
    await t.pump();
    await t.pump();
    expect(drawn(t)?.isCloneOf(big), isTrue);
  });
}
