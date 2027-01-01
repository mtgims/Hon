import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/plain_picture.dart';
import 'package:hon/ui/widgets.dart';

// 2 x 2: red, half clear green; blue, clear.
final _pixels = Uint8List.fromList([255, 0, 0, 255, 0, 128, 0, 128, 0, 0, 255, 255, 0, 0, 0, 0]);

Future<ui.Codec> _decoded() async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(_pixels);
  return ui.ImageDescriptor.raw(buffer, width: 2, height: 2, pixelFormat: ui.PixelFormat.rgba8888).instantiateCodec();
}

/// A decoder whose pictures the test can look at afterwards.
class _Codec implements ui.Codec {
  _Codec(this.frameCount, this.image);
  final ui.Image image;
  @override
  final int frameCount;
  @override
  int get repetitionCount => 0;
  var disposed = false;
  @override
  Future<ui.FrameInfo> getNextFrame() async => _Frame(image);
  @override
  void dispose() => disposed = true;
}

class _Frame implements ui.FrameInfo {
  _Frame(this.image);
  @override
  final ui.Image image;
  @override
  Duration get duration => Duration.zero;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a still picture keeps its size, colours and clear parts, and the decoded one is let go', () async {
    final from = (await (await _decoded()).getNextFrame()).image;
    final codec = _Codec(1, from), plain = withoutSmaller(codec);
    final image = (await plain.getNextFrame()).image;
    expect((image.width, image.height), (2, 2));
    expect((await image.toByteData())!.buffer.asUint8List(), _pixels);
    expect(from.debugDisposed, isTrue);
    plain.dispose();
    expect(codec.disposed, isTrue);
  });

  test('pictures are drawn one at a time', () async {
    final busy = Completer<void>();
    unawaited(drawing.run(() => busy.future));
    var done = false;
    final frame = withoutSmaller(await _decoded()).getNextFrame().whenComplete(() => done = true);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(done, isFalse);
    busy.complete();
    expect((await frame).image.width, 2);
  });

  test('a moving picture is left as it is', () async {
    final codec = _Codec(3, (await (await _decoded()).getNextFrame()).image);
    expect(withoutSmaller(codec), same(codec));
  });

  testWidgets('covers come without smaller versions, pages and covers to be read with them', (t) async {
    await t.runAsync(() async {
      final png = (await (await (await _decoded()).getNextFrame()).image.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
      final was = plainCovers;
      plainCovers = true;
      addTearDown(() => plainCovers = was);
      for (final (page, read) in [(false, false), (true, false), (false, true)]) {
        final decodes = <ui.Codec>[];
        final box = BoxImage(MemoryImage(png), width: 2, height: 2, fit: BoxFit.cover, page: page, read: read);
        final given = Completer<ui.Image>();
        box.loadImage(await box.obtainKey(ImageConfiguration.empty), (buffer, {getTargetSize}) async {
          final c = _Codec(1, (await (await _decoded()).getNextFrame()).image);
          decodes.add(c);
          return c;
        }).addListener(ImageStreamListener((i, _) => given.complete(i.image)));
        await given.future;
        expect((decodes.single as _Codec).image.debugDisposed, isTrue, reason: 'the decoder\'s own handle');
        expect((await given.future).isCloneOf((decodes.single as _Codec).image), page || read);
      }
    });
  });

  testWidgets("a cover's colour is read from a decoded copy, not from the one shown", (t) async {
    await t.runAsync(() async {
      final png = (await (await (await _decoded()).getNextFrame()).image.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
      final was = plainCovers;
      plainCovers = true;
      addTearDown(() => plainCovers = was);
      final shown = BoxImage(MemoryImage(png), width: 2, height: 2, fit: BoxFit.cover), up = Completer<void>();
      shown.resolve(ImageConfiguration.empty).addListener(ImageStreamListener((_, _) => up.complete()));
      await up.future;
      final c = await coverPixels(shown);
      expect((c!.width, c.height), (2, 2));
      expect(c.rgba.buffer.asUint8List(), _pixels);
      final cache = PaintingBinding.instance.imageCache;
      final read = BoxImage(shown.image, width: 128, height: 128, fit: BoxFit.contain, read: true);
      expect(cache.statusForKey(await read.obtainKey(ImageConfiguration.empty)).tracked, isTrue);
    });
  });
}
