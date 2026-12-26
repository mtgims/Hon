import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/page_glow.dart';

/// A page [w]×[h] whose pixels [at] gives as 0xRRGGBB.
PageColors page(int w, int h, int Function(int x, int y) at) {
  final px = Uint8List(w * h * 4);
  for (var i = 0; i < w * h; i++) {
    final c = at(i % w, i ~/ w);
    px.setAll(i * 4, [c >> 16 & 255, c >> 8 & 255, c & 255, 255]);
  }
  return PageColors(px, w, h);
}

List<int> pixel(Uint8List glow, double x, double y) {
  final i = ((y * glowSize).floor() * glowSize + (x * glowSize).floor()) * 4;
  return glow.sublist(i, i + 4);
}

const dark = (light: false, tint: null), light = (light: true, tint: null);
const red = 0xff0000, blue = 0x0000ff;

void main() {
  test("between two chapters the last page's end turns into the next one's start, clear at both ends", () {
    // Blue at the top and red at the end, then blue at the start and red below: only the near ends count.
    final above = page(40, 200, (_, y) => y < 100 ? blue : red), below = page(40, 200, (_, y) => y < 100 ? blue : red);
    final wash = washBetween(above, below, dark);
    expect(pixel(wash, .5, 0)[3], 0);
    expect(pixel(wash, .5, .999)[3], 0);
    final [r, g, b, a] = pixel(wash, .5, .33);
    expect([r, g, b, a], [closeTo(191, 1), 0, 0, 255], reason: 'red, darkened by a quarter');
    final [r2, _, b2, _] = pixel(wash, .5, .66);
    expect([r2, b2], [0, closeTo(191, 1)]);
  });

  test("an edge's light starts with the page's colours there and is gone at the far end and the sides", () {
    final p = page(100, 140, (_, y) => y > 90 ? red : blue);
    final under = edgeGlow(p, dark, top: false);
    expect(pixel(under, .5, edgeBehind + .02)[0], greaterThan(120));
    expect(pixel(under, .5, .999)[3], lessThan(3));
    expect(pixel(under, 0, .5)[3], lessThan(3));
    final over = edgeGlow(p, dark, top: true);
    expect(pixel(over, .5, 1 - edgeBehind - .02)[2], greaterThan(120), reason: "the page's top, blue");
    expect(pixel(over, .5, 0)[3], lessThan(3));
  });

  test("a black and white page takes the cover's colour; one with colours keeps its own", () {
    final grey = page(40, 60, (x, _) => x.isEven ? 0xffffff : 0x000000), colored = page(40, 60, (_, _) => red);
    const tone = (light: false, tint: blue);
    final [r, _, b, _] = pixel(washBehind(grey, tone), .5, .5);
    expect(b, greaterThan(r + 40));
    expect(pixel(washBehind(colored, tone), .5, .5), [closeTo(191, 1), 0, 0, 255]);
    final [r2, g2, b2, _] = pixel(washBehind(grey, dark), .5, .5);
    expect((r2, r2), (g2, b2), reason: 'no cover colour known: grey');
  });

  test('a little colour on a white page shows, instead of the paper', () {
    final [r, g, _, _] = pixel(washBehind(page(40, 40, (x, _) => x % 4 == 0 ? red : 0xffffff), dark), .5, .5);
    expect(r, greaterThan(g * 3));
  });

  test('text reads on it: a white page is dark enough for white text, a black one light enough for black', () {
    expect(pixel(washBehind(page(20, 20, (_, _) => 0xffffff), dark), .5, .5)[0], lessThanOrEqualTo(110));
    expect(pixel(washBehind(page(20, 20, (_, _) => 0), light), .5, .5)[0], greaterThanOrEqualTo(150));
  });

  test('a page of one pixel, or all clear, gives a glow and no error', () {
    expect(washBehind(page(1, 1, (_, _) => red), dark), hasLength(glowSize * glowSize * 4));
    expect(edgeGlow(PageColors(Uint8List(16), 2, 2), dark, top: true), hasLength(glowSize * glowSize * 4));
  });
}
