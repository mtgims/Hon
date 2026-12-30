import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:avif/avif.dart';
import 'package:extension_engine/extension_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/image_size.dart';
import 'package:hon/core/images.dart';
import 'package:hon/core/models.dart';
import 'package:hon/core/unscramble.dart';
import 'package:hon/extensions/extension_source.dart';
import 'package:hon/sources/source.dart';

// 64×48: red and green above, blue and yellow below.
final quarters = File('packages/page_codec/test/images/quarters.webp').readAsBytesSync();
const swapped = [[0, 0, 32, 24, 32, 24], [32, 0, 32, 24, 0, 24], [0, 24, 32, 24, 32, 0], [32, 24, 32, 24, 0, 0]];

Future<ExtensionSource> source(String methods) async {
  final code = "var extension = { manifest: { id: 'sealed.site', name: 'Sealed', version: '1.0.0', api: 1, requires: ['sealedPages'] }, async search() { return { items: [] }; }, $methods };";
  final s = ExtensionSource(Extension(code: code, manifest: await Extension.readManifest(code), cache: ExtensionCache()));
  addTearDown(s.ext.dispose);
  return s;
}

Future<ui.Image> shown(Uint8List file, {ui.TargetImageSizeCallback? size}) async =>
    (await (await decodeImageBuffer(await imageBuffer(file), getTargetSize: size)).getNextFrame()).image;

/// Red, green and blue at each point.
Future<List<int>> colours(ui.Image image, List<(int, int)> points) async {
  final px = (await image.toByteData())!;
  return [for (final (x, y) in points) px.getUint32((y * image.width + x) * 4) >> 8];
}

void main() {
  const spots = [(10, 10), (50, 10), (10, 40), (50, 40)];
  final page = Gallery(source: 'sealed.site', id: '1', title: '');

  testWidgets('a shuffled WebP keeps its file, and shows with its pieces in place', (t) async {
    await t.runAsync(() async {
      final kept = await unscramble(quarters, Unscramble.parse({'pieces': swapped}, 64, 48));
      expect(kept.sublist(12, quarters.length), quarters.sublist(12));
      expect((imageSize(kept), cutOff(kept)), ((width: 64, height: 48), false));

      expect(await colours(await shown(kept), spots), [0xffff00, 0x0000ff, 0x00ff00, 0xff0000]);
      final small = await shown(kept, size: (w, h) => ui.TargetImageSize(width: w ~/ 2));
      expect((small.width, small.height), (32, 24));
    });
  });

  testWidgets('shows from memory where no file can be made', (t) async {
    avifFilePath = (_) => '/nowhere/pixels';
    addTearDown(() {
      avifViaFile = true;
      avifFilePath = (AvifFile f) => f.path;
    });
    await t.runAsync(() async {
      final kept = await unscramble(quarters, Unscramble.parse({'pieces': swapped}, 64, 48));
      expect(await colours(await shown(kept), spots), [0xffff00, 0x0000ff, 0x00ff00, 0xff0000]);
    });
  });

  testWidgets('a page that leaves Hon is whole for other apps', (t) async {
    await t.runAsync(() async {
      final kept = await unscramble(quarters, Unscramble.parse({'pieces': swapped}, 64, 48));
      final saved = await wholePage(kept);
      // Flutter's own decoder, which knows nothing of the arrangement.
      final codec = await ui.instantiateImageCodec(saved);
      final seen = await colours((await codec.getNextFrame()).image, spots);
      for (final (i, want) in [0xffff00, 0x0000ff, 0x00ff00, 0xff0000].indexed) {
        for (final shift in [16, 8, 0]) {
          expect(seen[i] >> shift & 255, closeTo(want >> shift & 255, 12));
        }
      }
      expect(await wholePage(quarters), same(quarters));
    });
  });

  test('a mirrored piece of a PNG is mirrored too', () async {
    final png = File('test/support/corners.png').readAsBytesSync();
    for (final (flip, want) in [(1, [0x00ff00, 0xff0000, 0xffff00, 0x0000ff]), (2, [0x0000ff, 0xffff00, 0xff0000, 0x00ff00]), (3, [0xffff00, 0x0000ff, 0x00ff00, 0xff0000])]) {
      final fixed = await unscramble(png, Unscramble.parse({'pieces': [[0, 0, 16, 16, 0, 0, flip]]}, 16, 16));
      final image = (await (await ui.instantiateImageCodec(fixed)).getNextFrame()).image;
      expect(await colours(image, const [(2, 2), (13, 2), (2, 13), (13, 13)]), want, reason: '$flip');
    }
    expect(() => Unscramble.parse({'pieces': [[0, 0, 16, 16, 0, 0, 4]]}, 16, 16), throwsFormatException);
  });

  // RFC 8188, 3.1.
  Uint8List b64(String s) => base64Url.decode(s.padRight((s.length + 3) ~/ 4 * 4, '='));
  final walrus = b64('I1BsxtFttlv3u_Oo94xnmwAAEAAA-NAVub2qFgBEuQKRapoZu-IxkIva3MEB1PD-ly8Thjg');
  final key = [for (final b in b64('yqdlZ-tYemfogSmv7Ws5PQ')) b.toRadixString(16).padLeft(2, '0')].join();

  test('an encrypted page is opened with its key, and says its own size', () async {
    final s = await source("async pages() { return [{ url: 'https://a.example/1', seal: { aes128gcm: '$key' }, width: 720, height: 14000 }, { url: 'https://a.example/2', seal: { aes128gcm: 'c0ffee' } }, { url: 'https://a.example/3', seal: { other: '00' } }]; }");
    final u = await s.pageUrl(page, 0);
    expect(utf8.decode(await s.fixPage(u, walrus)), 'I am the walrus');
    expect(await s.pageSize(u, walrus), (width: 720, height: 14000));

    final wrong = await s.pageUrl(page, 1);
    await expectLater(s.fixPage(wrong, walrus), throwsA(isA<SourceException>().having((e) => e.message, 'message', contains('Sealed'))));
    expect(await s.pageSize(wrong, walrus), isNull);
    // Encrypted some way this Hon doesn't know: no page, never the raw file.
    await expectLater(s.pageUrl(page, 2), throwsA(isA<SourceException>()));
  });

  test('the end of a file says how to read the rest', () async {
    final s = await source(r'''
  async pages() { return [{ url: 'https://a.example/1', tail: 3, scramble: 'plan' }]; },
  tail(r) { if (r.bytes.length !== 3 || r.scramble !== 'plan') throw new Error('not what was asked for'); return { length: r.length - 3, xor: [r.bytes[0]], scramble: r.bytes[1] }; },
  unscramble(r) { return { pieces: [[0, 0, r.width, r.height, 0, 0, r.scramble]] }; },
''');
    final u = await s.pageUrl(page, 0);
    final sent = Uint8List.fromList([...xorBytes(quarters, Uint8List.fromList([0x5a])), 0x5a, 3, 9]);
    final image = await shown(await s.fixPage(u, sent));
    expect(await colours(image, spots), [0xffff00, 0x0000ff, 0x00ff00, 0xff0000]);
  });

  test('a page with a short-lived address is asked for before each download', () async {
    final s = await source(r'''
  asked: 0,
  async pages() { return [{ later: { token: 't1' } }]; },
  async page(r) { return { url: 'https://a.example/' + r.later.token, headers: { 'X-Sig': String(++this.asked) } }; },
''');
    for (final n in ['1', '2']) {
      final u = await s.pageUrl(page, 0);
      expect('$u', 'https://a.example/t1');
      expect(s.headersFor(u)['x-sig'], n);
    }
    expect(await s.listedPageUrl(page, 0), isNull);
  });
}
