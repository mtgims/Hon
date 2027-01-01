import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:page_codec/page_codec.dart';
import 'package:test/test.dart';

const red = 0xff0000, green = 0x00ff00, blue = 0x0000ff, yellow = 0xffff00, white = 0xffffff;

Uint8List b64(String s) => base64Url.decode(s.padRight((s.length + 3) ~/ 4 * 4, '='));
Uint8List picture(String name) => File('test/images/$name.webp').readAsBytesSync();

/// The colour at each of [points] of the page [file] holds.
List<int> colours(Uint8List file, Arrangement a, List<(int, int)> points) => using((arena) {
      final length = a.width * a.height * 4;
      final out = arena<Uint8>(length);
      decodeArranged(file, a, out, length);
      int at((int, int) p) {
        final i = (p.$2 * a.width + p.$1) * 4;
        return out[i] << 16 | out[i + 1] << 8 | out[i + 2];
      }

      return [for (final p in points) at(p)];
    });

Arrangement plan(int w, int h, List<List<int>> pieces) => Arrangement(w, h, Int32List.fromList([for (final p in pieces) ...p]));

void main() {
  group('unseal', () {
    // RFC 8188, 3.1 and 3.2.
    test('opens a file of one record', () {
      final sealed = b64('I1BsxtFttlv3u_Oo94xnmwAAEAAA-NAVub2qFgBEuQKRapoZu-IxkIva3MEB1PD-ly8Thjg');
      expect(utf8.decode(unseal(sealed, b64('yqdlZ-tYemfogSmv7Ws5PQ'))), 'I am the walrus');
    });
    test('opens a file of two padded records with a key id', () {
      final sealed = b64('uNCkWiNYzKTnBN9ji3-qWAAAABkCYTHOG8chz_gnvgOqdGYovxyjuqRyJFjEDyoF1Fvkj6hQPdPHI51OEUKEpgz3SsLWIqS_uA');
      expect(utf8.decode(unseal(sealed, b64('BO3ZVPxUlnLORbVGMpbT1Q'))), 'I am the walrus');
    });
    test('refuses a wrong key, a changed file, and one cut off', () {
      final sealed = b64('uNCkWiNYzKTnBN9ji3-qWAAAABkCYTHOG8chz_gnvgOqdGYovxyjuqRyJFjEDyoF1Fvkj6hQPdPHI51OEUKEpgz3SsLWIqS_uA');
      final key = b64('BO3ZVPxUlnLORbVGMpbT1Q');
      expect(() => unseal(sealed, b64('yqdlZ-tYemfogSmv7Ws5PQ')), throwsA(isA<PageCodecException>()));
      expect(() => unseal(Uint8List.fromList(sealed)..[30] ^= 1, key), throwsA(isA<PageCodecException>()));
      // Cut at the end of the first record, which says another follows.
      expect(() => unseal(sealed.sublist(0, 23 + 25), key), throwsA(isA<PageCodecException>()));
      for (final n in [0, 15, 20, 21, 23, 24]) {
        expect(() => unseal(sealed.sublist(0, n), key), throwsA(isA<PageCodecException>()), reason: '$n bytes');
      }
    });
  });

  // quarters.webp is 64×48: red and green above, blue and yellow below.
  const spots = [(10, 10), (50, 10), (10, 40), (50, 40)];
  test('puts tiles that trade places back', () {
    final a = plan(64, 48, [[0, 0, 32, 24, 32, 0, 0], [32, 0, 32, 24, 0, 24, 0], [0, 24, 32, 24, 0, 0, 0], [32, 24, 32, 24, 32, 24, 0]]);
    expect(colours(picture('quarters'), a, spots), [blue, red, green, yellow]);
  });
  test('puts pieces of any size on a page of another size, white where none goes', () {
    final a = plan(100, 48, [[32, 24, 32, 24, 0, 0, 0], [0, 0, 16, 48, 84, 0, 0]]);
    expect(colours(picture('quarters'), a, [(10, 10), (50, 10), (90, 10), (90, 40)]), [yellow, white, red, blue]);
  });
  test('mirrors a piece, alone and among tiles that trade places', () {
    // corners.webp is 16×16 with a colour in each corner.
    const corners = [(2, 2), (13, 2), (2, 13), (13, 13)];
    for (final (flip, seen) in [(0, [red, green, blue, yellow]), (1, [green, red, yellow, blue]), (2, [blue, yellow, red, green]), (3, [yellow, blue, green, red])]) {
      expect(colours(picture('corners'), plan(16, 16, [[0, 0, 16, 16, 0, 0, flip]]), corners), seen, reason: 'in place, $flip');
      expect(colours(picture('corners'), plan(20, 16, [[0, 0, 16, 16, 4, 0, flip]]), [for (final (x, y) in corners) (x + 4, y)]), seen, reason: 'moved, $flip');
    }
    final halves = plan(16, 16, [[0, 0, 8, 16, 8, 0, 2], [8, 0, 8, 16, 0, 0, 0]]);
    expect(colours(picture('corners'), halves, corners), [green, blue, yellow, red]);
  });

  test('refuses pieces outside the picture or the page, and a file that is no WebP', () {
    for (final p in [[40, 0, 32, 24, 0, 0, 0], [0, 0, 32, 24, 40, 0, 0], [-1, 0, 8, 8, 0, 0, 0], [0, 0, 8, 8, 0, 0, 4], [0, 0, 0, 8, 0, 0, 0], [0x7fffffff, 0, 0x7fffffff, 8, 0, 0, 0]]) {
      expect(() => colours(picture('quarters'), plan(64, 48, [p]), spots), throwsA(isA<PageCodecException>()), reason: '$p');
    }
    expect(() => colours(Uint8List.fromList(utf8.encode('<html>nothing here</html>')), plan(64, 48, []), spots), throwsA(isA<PageCodecException>()));
    expect(() => colours(picture('quarters').sublist(0, 40), plan(64, 48, []), spots), throwsA(isA<PageCodecException>()));
  });

  test('an arrangement stays with its file, which is still a WebP', () {
    final a = plan(64, 48, [[0, 0, 32, 24, 32, 24, 3], [32, 0, 32, 24, 0, 0, 0]]);
    final file = arranged(picture('quarters'), a);
    final read = arrangementOf(file)!;
    expect((read.width, read.height), (64, 48));
    expect(read.pieces, a.pieces);
    expect(ByteData.sublistView(file).getUint32(4, Endian.little) + 8, file.length);
    expect(arrangementOf(picture('quarters')), isNull);
    expect(arrangementOf(file.sublist(0, file.length - 4)), isNull);
  });

  test('a picture says its size, whatever its format', () {
    Uint8List bytes(List<int> b, int length) => Uint8List(length)..setAll(0, b);
    expect(pictureSize(picture('quarters')), (64, 48));
    expect(pictureSize(bytes([0x89, 0x50, 0x4e, 0x47, 13, 10, 26, 10, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52, 0, 0, 3, 32, 0, 1, 0, 0], 40)), (800, 65536));
    // WebP's extended header: one less than each side, in three bytes.
    expect(pictureSize(bytes([...ascii.encode('RIFF'), 0, 0, 0, 0, ...ascii.encode('WEBPVP8X'), 10, 0, 0, 0, 0, 0, 0, 0, 0x1f, 3, 0, 0xff, 0x3f, 0], 40)), (800, 16384));
    // Its lossless one: 14 bits each.
    expect(pictureSize(bytes([...ascii.encode('RIFF'), 0, 0, 0, 0, ...ascii.encode('WEBPVP8L'), 9, 0, 0, 0, 0x2f, 0x1f, 0xc3, 0xff, 0x0f], 40)), (800, 16384));
    // A JPEG's frame after a table, and a progressive one's.
    for (final sof in [0xc0, 0xc2]) {
      expect(pictureSize(bytes([0xff, 0xd8, 0xff, 0xc4, 0, 4, 9, 9, 0xff, sof, 0, 17, 8, 0x36, 0x65, 2, 0xd0], 40)), (720, 13925));
    }
    expect(pictureSize(bytes([0xff, 0xd8, 0xff, 0xda, 0, 4], 40)), isNull);
    expect(pictureSize(bytes(ascii.encode('GIF89a'), 40)), isNull);
    for (var n = 0; n < 30; n++) {
      pictureSize(picture('quarters').sublist(0, n));
      pictureSize(bytes([0xff, 0xd8, 0xff, 0xff, 0xff], 5).sublist(0, n.clamp(0, 5)));
    }
  });

  test('a PNG is averaged down, and one that lies about its size refused', () {
    // 4×2, gray: 0 100 10 20 over 200 100 30 40.
    final png = base64.decode('iVBORw0KGgoAAAANSUhEUgAAAAQAAAACCAAAAABawyK/AAAAEklEQVR4nGNgSOESYTiRIqcBAAiYAfW/xWgRAAAAAElFTkSuQmCC');
    expect(shrinkPng(png, 4, 2, 2, 1), [100, 100, 100, 255, 25, 25, 25, 255]);
    expect(() => shrinkPng(png, 4, 3, 2, 1), throwsA(isA<PageCodecException>()));
  });

  test('a saved page is whole, without an arrangement', () {
    final a = plan(64, 48, [[0, 0, 32, 24, 32, 24, 0], [32, 0, 32, 24, 0, 24, 0], [0, 24, 32, 24, 32, 0, 0], [32, 24, 32, 24, 0, 0, 0]]);
    final saved = saveArranged(arranged(picture('quarters'), a), a);
    expect(arrangementOf(saved), isNull);
    final seen = colours(saved, plan(64, 48, [[0, 0, 64, 48, 0, 0, 0]]), spots);
    for (final (i, want) in [yellow, blue, green, red].indexed) {
      for (final shift in [16, 8, 0]) {
        expect(seen[i] >> shift & 255, closeTo(want >> shift & 255, 12), reason: 'spot $i');
      }
    }
  });
}
