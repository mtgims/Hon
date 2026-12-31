import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/cover_colors.dart';

Uint8List pixels(List<(int, (int, int, int))> runs) => Uint8List.fromList([
      for (final (n, (r, g, b)) in runs)
        for (var i = 0; i < n; i++) ...[r, g, b, 255],
    ]);

void main() {
  test('a cover takes its most vivid colour that covers a fair share of it', () {
    // Mostly a dark page, a fifth deep red, a little pale blue.
    final seed = coverSeed(pixels([(700, (20, 20, 24)), (200, (200, 30, 40)), (100, (200, 210, 230))]));
    expect(seed, 0xFFC81E28);
  });

  test('shades of one colour count together: many reds win over one blue larger than any of them', () {
    final reds = [for (var i = 0; i < 8; i++) (60, (110 + i * 18, 20 + i * 6, 24 + i * 6))];
    final seed = coverSeed(pixels([(300, (20, 20, 24)), ...reds, (220, (89, 118, 185))]))!;
    expect(seed >> 16 & 255, greaterThan(2 * (seed & 255)), reason: 'a red: ${seed.toRadixString(16)}');
  });

  test('skin over half the cover leaves the colour to a smaller vivid one', () {
    expect(coverSeed(pixels([(550, (240, 208, 188)), (200, (200, 30, 40)), (250, (255, 255, 255))])), 0xFFC81E28);
  });

  test('a grey or black-and-white cover has no colour, nor one with a speck of it', () {
    expect(coverSeed(pixels([(500, (0, 0, 0)), (500, (255, 255, 255))])), isNull);
    expect(coverSeed(pixels([(1000, (128, 128, 128))])), isNull);
    expect(coverSeed(pixels([(999, (240, 240, 240)), (1, (200, 30, 40))])), isNull);
  });

  test('a large picture is read at evenly spread pixels, a small one whole', () {
    // 256 × 384, red over blue: every third pixel of every third row.
    final big = pixels([(256 * 192, (200, 30, 40)), (256 * 192, (30, 40, 200))]);
    final few = spread(ByteData.sublistView(big), 256, 384);
    expect(few.length ~/ 4, 86 * 128);
    expect([few.sublist(0, 4), few.sublist(few.length - 4)], [[200, 30, 40, 255], [30, 40, 200, 255]]);
    final small = pixels([(6, (1, 2, 3))]);
    expect(spread(ByteData.sublistView(small), 2, 3), small);
  });

  test('see-through pixels count for nothing', () {
    final clear = Uint8List.fromList([for (var i = 0; i < 100; i++) ...[0, 200, 0, 0]]);
    expect(coverSeed(clear), isNull);
  });

  test("a cover's colour is worked out once; a picture that couldn't be had is asked for again", () async {
    final colors = CoverColors();
    var asked = 0;
    Future<CoverPixels?> red() async {
      asked++;
      return (rgba: ByteData.sublistView(pixels([(10, (200, 30, 40))])), width: 5, height: 2);
    }

    expect(await Future.wait([colors.of('a', red), colors.of('a', red)]), [0xFFC81E28, 0xFFC81E28]);
    expect(await colors.of('a', red), 0xFFC81E28);
    expect(asked, 1);
    expect(colors.known('a'), (true, 0xFFC81E28));

    var missing = 0;
    Future<CoverPixels?> none() async {
      missing++;
      return null;
    }

    expect(await colors.of('b', none), isNull);
    expect(colors.known('b'), (false, null));
    await colors.of('b', none);
    expect(missing, 2);
  });

  test("a list's covers have their colour worked out once it rests, not those gone by then", () async {
    final colors = CoverColors(rest: const Duration(milliseconds: 60));
    final asked = <String>[];
    Future<CoverPixels?> Function() red(String key) => () async {
          asked.add(key);
          return (rgba: ByteData.sublistView(pixels([(10, (200, 30, 40))])), width: 5, height: 2);
        };
    colors.soon('a', red('a'));
    final gone = colors.soon('b', red('b'));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    colors.soon('c', red('c'));
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(asked, isEmpty, reason: 'c came on screen 40 ms ago');
    gone();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(asked, ['a', 'c']);
    expect(colors.known('a'), (true, 0xFFC81E28));
    colors.soon('a', red('a'));
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(asked, ['a', 'c'], reason: 'known already');
  });
}
