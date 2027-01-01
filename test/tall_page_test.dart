// Pages taller than a graphics chip holds, decoded and drawn in pieces.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/app.dart';
import 'package:hon/core/images.dart';
import 'package:hon/core/linked_covers.dart';
import 'package:hon/core/local_pages.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/pieced_image.dart';
import 'package:hon/core/secrets.dart';
import 'package:hon/ui/page_picture.dart';
import 'package:hon/ui/reader_screen.dart';
import 'package:hon/ui/widgets.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:page_codec/page_codec.dart';

import 'reader_decode_test.dart' show load;

/// Red tells which hundred of rows a row is in, green which row of it.
int red(int y) => y ~/ 100;
int green(int y) => y % 100 * 2;

img.Image ladder(int width, int height) {
  final p = img.Image(width: width, height: height);
  for (final at in p) {
    at.setRgb(red(at.y), green(at.y), 40);
  }
  return p;
}

/// Blocks of 100 rows, which a lossy file keeps.
img.Image blocks(int width, int height) {
  final p = img.Image(width: width, height: height);
  for (final at in p) {
    at.setRgb(at.y ~/ 100, 0, 40);
  }
  return p;
}

ui.TargetImageSize asIs(int w, int h) => const ui.TargetImageSize();

Future<PiecedImage?> pieced(Uint8List file, [ui.TargetImageSizeCallback size = asIs]) async {
  final codec = await decodeInPieces(await imageBuffer(file), size);
  return codec == null ? null : (await codec.getNextFrame()).image as PiecedImage;
}

/// [draw]n on white, [width]×[height].
Future<ByteData> painted(Widget Function() draw, WidgetTester t, int width, int height) async {
  t.view
    ..physicalSize = Size(width.toDouble(), height.toDouble())
    ..devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final key = GlobalKey();
  await t.pumpWidget(RepaintBoundary(key: key, child: ColoredBox(color: const Color(0xFFFFFFFF), child: draw())));
  return (await t.runAsync(() async {
    final shot = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
    return shot.toByteData();
  }))!;
}

void main() {
  setUp(() => longest = Future.value(8192));
  tearDown(() => longest = null);

  testWidgets('a page the chip holds is one picture, and one over its limit is in pieces', (t) async {
    await t.runAsync(() async {
      // Nothing here holds more than 16,384.
      longest = null;
      expect(await pieced(img.encodePng(ladder(4, 16384))), isNull);
      expect((await pieced(img.encodePng(ladder(4, 16500))))!.height, 16500);
      longest = Future.value(4096);
      expect((await pieced(img.encodePng(ladder(4, 5000))))!.pieces, hasLength(3));
    });
  });

  testWidgets('a tall PNG, JPEG or WebP comes in pieces with every row in its place', (t) async {
    await t.runAsync(() async {
      final webp = saveArranged(File('packages/page_codec/test/images/quarters.webp').readAsBytesSync(),
          Arrangement(16, 9000, Int32List.fromList([0, 0, 16, 24, 0, 0, 0, 0, 24, 16, 24, 0, 8976, 0])));
      for (final (name, file, exact) in [
        ('png', img.encodePng(ladder(16, 9000)), true),
        ('jpeg', img.encodeJpg(blocks(16, 9000), quality: 100), false),
      ]) {
        final image = (await pieced(file))!;
        expect((image.width, image.height, image.pieces.length), (16, 9000, 5), reason: name);
        for (final p in image.pieces) {
          final px = (await p.image.toByteData())!;
          for (final y in [p.top.toInt(), (p.top.toInt() + p.to.toInt()) ~/ 2, p.to.toInt() - 1]) {
            final at = (y - p.from.toInt()) * 16 * 4, want = y ~/ 100;
            expect(px.getUint8(at), exact ? want : closeTo(want, 4), reason: '$name, row $y');
            if (exact) expect(px.getUint8(at + 1), green(y));
          }
        }
      }
      final avif = (await pieced(File('packages/avif/test/images/tall_page.avif').readAsBytesSync()))!;
      expect((avif.width, avif.height, avif.pieces.length), (800, 15000, 8));
      final image = (await pieced(webp))!;
      final top = (await image.pieces.first.image.toByteData())!, last = image.pieces.last;
      final end = (await last.image.toByteData())!;
      expect([for (var i = 0; i < 3; i++) top.getUint8(i)], [closeTo(255, 12), closeTo(0, 12), closeTo(0, 12)]);
      expect([for (var i = 0; i < 3; i++) end.getUint8(end.lengthInBytes - 64 + i)], [closeTo(0, 12), closeTo(0, 12), closeTo(255, 12)]);
    });
  });

  testWidgets('one drawn smaller than that comes whole, and so does one with colors of its own', (t) async {
    await t.runAsync(() async {
      final tall = img.encodePng(ladder(16, 9000));
      expect(await pieced(tall, (w, h) => ui.TargetImageSize(width: w ~/ 2, height: h ~/ 2)), isNull);
      expect(await pieced(img.encodePng(ladder(16, 8000))), isNull);

      // A profile that isn't the screen's usual one.
      final other = ladder(16, 9000)..iccProfile = img.IccProfile('Adobe', img.IccProfileCompression.none, Uint8List.fromList('Adobe RGB (1998)'.codeUnits));
      final buffer = await imageBuffer(img.encodePng(other));
      expect(await decodeInPieces(buffer, asIs), isNull);
      final whole = (await (await decodeImageBuffer(buffer)).getNextFrame()).image;
      expect((whole.width, whole.height), (16, 9000), reason: 'still there to be read the usual way');

      // A thread of a page, which would take a hundred files.
      expect(await pieced(img.encodePng(img.Image(width: 1, height: 200000))), isNull);

      // Cut off in the middle.
      expect(await pieced(Uint8List.sublistView(tall, 0, tall.length ~/ 2)), isNull);
    });
  });

  testWidgets('one file a page in pieces came from is enough for its copies, and nothing is left of it', (t) async {
    await t.runAsync(() async {
      final image = (await pieced(img.encodePng(ladder(16, 9000))))!, copy = image.clone();
      expect(copy.isCloneOf(image), isTrue);
      image.dispose();
      expect(copy.pieces.every((p) => !p.image.debugDisposed), isTrue);
      copy.dispose();
      expect(copy.pieces.every((p) => p.image.debugDisposed), isTrue);
      if (Platform.isLinux) {
        final open = [for (final f in Directory('/proc/self/fd').listSync(followLinks: false)) if (f is Link) _target(f)];
        expect(open.where((l) => l.startsWith('/memfd:hon')), isEmpty);
      }
    });
  });

  testWidgets('its pieces meet where they are joined, at any size', (t) async {
    final dark = img.fill(img.Image(width: 40, height: 9000), color: img.ColorRgb8(20, 20, 20));
    final image = (await t.runAsync(() => pieced(img.encodePng(dark))))!;
    for (final height in [1000, 777, 1333]) {
      final px = await painted(() => PagePicture(image, fit: BoxFit.fill), t, 40, height);
      for (var y = 1; y < height - 1; y++) {
        expect(px.getUint8((y * 40 + 20) * 4), inInclusiveRange(18, 22), reason: 'row $y of $height');
      }
    }
    await t.pumpWidget(const SizedBox());
    image.dispose();
  });

  testWidgets('a part of it is drawn from the pieces it is in', (t) async {
    final image = (await t.runAsync(() => pieced(img.encodePng(ladder(40, 9000)))))!;
    // Rows 1800 to 2700, over the first join, at their own size.
    final px = await painted(() => PagePicture(image, fit: BoxFit.fill, part: const Rect.fromLTRB(0, .2, 1, .3)), t, 40, 900);
    for (final y in [0, 100, 247, 248, 249, 500, 899]) {
      expect(px.getUint8((y * 40 + 20) * 4), closeTo(red(1800 + y), 1), reason: 'row $y');
      expect(px.getUint8((y * 40 + 20) * 4 + 1), closeTo(green(1800 + y), 3), reason: 'row $y');
    }
    await t.pumpWidget(const SizedBox());
    image.dispose();
  });

  testWidgets('a cover longer than the chip holds keeps its shape, however it is read', (t) async {
    await t.runAsync(() async {
      longest = Future.value(16384);
      final d = await Directory.systemTemp.createTemp();
      addTearDown(() => d.deleteSync(recursive: true));
      Future<(int, int)> cover(ImageProvider image, Size box) async {
        final done = Completer<(int, int)>();
        BoxImage(image, width: box.width.toInt(), height: box.height.toInt(), fit: BoxFit.cover).resolve(ImageConfiguration.empty).addListener(
            ImageStreamListener((i, _) => done.complete((i.image.width, i.image.height)), onError: (Object e, _) => done.completeError(e)));
        return done.future;
      }

      for (final (w, h, box, shown) in [
        (64, 32768, const Size(64, 96), (32, 16384)),
        (32768, 64, const Size(96, 64), (16384, 32)),
        (64, 32768, const Size(16, 24), (16, 8192)),
        (64, 9000, const Size(64, 96), (64, 9000)),
      ]) {
        final bytes = img.encodePng(img.Image(width: w, height: h));
        final file = await File('${d.path}/$w-$h.png').writeAsBytes(bytes);
        final zip = File('${d.path}/$w-$h.cbz')..writeAsBytesSync(ZipEncoder().encodeBytes(Archive()..add(ArchiveFile.bytes('1.png', bytes))));
        expect(await cover(FileImage(file), box), shown, reason: 'a file of $w×$h');
        expect(await cover(pageImage(archivePages(zip.path).single), box), shown, reason: '$w×$h in an archive');
      }
    });
  });

  testWidgets('the small copy of a linked cover keeps its shape', (t) async {
    await t.runAsync(() async {
      longest = Future.value(16384);
      final d = await Directory.systemTemp.createTemp();
      addTearDown(() => d.deleteSync(recursive: true));
      final page = FilePage(await File('${d.path}/1.png').writeAsBytes(img.encodePng(img.Image(width: 960, height: 65536))));
      final small = (await LinkedCovers(Directory('${d.path}/covers')).of('a', () async => page))! as FilePage;
      expect(pictureSize(await small.read()), (240, 480), reason: 'its top, as wide as all of it comes');
    });
  });

  testWidgets('the reader shows a tall page in pieces, at the size in its file, and others as before', (t) async {
    t.view
      ..physicalSize = const Size(400, 800)
      ..devicePixelRatio = 1;
    addTearDown(t.view.reset);
    late List<FilePage> files;
    await t.runAsync(() async {
      final d = await Directory.systemTemp.createTemp();
      addTearDown(() => d.deleteSync(recursive: true));
      app = await App.create(dataDir: d.path, libraryDir: '${d.path}/lib', secrets: Secrets(null), persist: false);
      files = [
        FilePage(await File('${d.path}/0.png').writeAsBytes(img.encodePng(ladder(400, 9000)))),
        FilePage(await File('${d.path}/1.png').writeAsBytes(img.encodePng(ladder(400, 600)))),
      ];
    });
    app.settings
      ..set('theme.motion', 'off')
      ..set('reader.mode', 'webtoon');
    Future<void> open(int start) async {
      await t.pumpWidget(MaterialApp(home: ReaderScreen(Gallery(source: 'local', id: 'tall', title: 'Tall', pages: 2), key: UniqueKey(), pages: files, start: start)));
      await load(t);
      await load(t);
    }

    await open(0);
    final shown = find.byWidgetPredicate((w) => w is PagePicture && w.image is PiecedImage);
    expect(shown, findsOneWidget);
    expect(t.getSize(shown), const Size(400, 9000));
    expect(fileSizes[pageImage(files[0])], const Size(400, 9000));
    await open(1);
    expect(find.byWidgetPredicate((w) => w is PagePicture && w.image is! PiecedImage), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });
}

String _target(Link l) {
  try {
    return l.targetSync();
  } on FileSystemException {
    return '';
  }
}
