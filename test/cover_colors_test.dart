import 'dart:io';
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
    var moving = true;
    colors.soon('a', red('a'), moving: () => moving);
    final gone = colors.soon('b', red('b'));
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(asked, isEmpty, reason: 'it scrolls');
    gone();
    moving = false;
    // Others that come on screen hold nothing up: a search brings them for a minute.
    for (var i = 0; i < 8; i++) {
      colors.soon('c', red('c'))();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    colors.soon('d', red('d'));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(asked, ['a', 'd']);
    expect(colors.known('a'), (true, 0xFFC81E28));
    colors.soon('a', red('a'));
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(asked, ['a', 'd'], reason: 'known already');
  });

  Future<CoverPixels?> Function() all(List<String> asked, String as, (int, int, int) color) => () async {
        asked.add(as);
        return (rgba: ByteData.sublistView(pixels([(10, color)])), width: 5, height: 2);
      };

  test('a page opened before the list rested has its colour at once, from the list', () async {
    final colors = CoverColors(rest: const Duration(hours: 1)), asked = <String>[];
    colors.soon('a', all(asked, 'a', (200, 30, 40)));
    final gone = colors.soon('b', all(asked, 'b', (200, 30, 40)));
    expect(await colors.now('b'), 0xFFC81E28);
    expect(asked, ['b']);
    expect(colors.now('c'), isNull);
    gone();
    colors.soon('a', all(asked, 'a', (200, 30, 40)))();
  });

  test("colours are there after a restart; a saved title's is looked at again, as its file may have changed", () async {
    final dir = Directory.systemTemp.createTempSync('colors');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/cache/colors.json'), asked = <String>[];
    final first = CoverColors(file: file);
    await first.of('https://a', all(asked, 'site', (200, 30, 40)));
    await first.of('local:b', all(asked, 'file', (200, 30, 40)));
    await first.of('https://grey', all(asked, 'grey', (128, 128, 128)));
    await first.flush();
    expect(file.readAsStringSync(), isNot(anyOf(contains('https'), contains('local:b'))), reason: 'which covers were seen stays out of it');

    final next = CoverColors(file: file, rest: const Duration(milliseconds: 10));
    await next.loaded;
    expect([for (final k in ['https://a', 'local:b', 'https://grey', 'https://new']) next.known(k)], [(true, 0xFFC81E28), (true, 0xFFC81E28), (true, null), (false, null)]);
    asked.clear();
    next.soon('https://a', all(asked, 'site', (30, 40, 200)));
    next.soon('local:b', all(asked, 'file', (30, 40, 200)));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(asked, ['file']);
    expect(next.known('local:b'), (true, 0xFF1E28C8));
    await next.flush();
  });

  test('a damaged file is no file', () async {
    final dir = Directory.systemTemp.createTempSync('colors');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/colors.json')..writeAsStringSync('{"a": 1');
    final colors = CoverColors(file: file);
    await colors.loaded;
    expect(colors.known('a'), (false, null));
  });
}
