// Which borders are found around a page's drawing, and how trimmed pages are measured.
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Rect, Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/page_glow.dart' show PageColors;
import 'package:hon/core/page_trim.dart';
import 'package:hon/core/reader_session.dart';

/// 200 x 300, [paper] all over, each of [ink] filled with its colour.
PageColors page(int paper, Map<Rect, int> ink, {int noise = 0}) {
  const w = 200, h = 300;
  final px = Uint8List(w * h * 4), random = math.Random(1);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final c = ink.entries.where((e) => x >= e.key.left && x < e.key.right && y >= e.key.top && y < e.key.bottom).lastOrNull?.value ?? paper;
      for (var k = 0; k < 3; k++) {
        px[(y * w + x) * 4 + k] = (c + (noise == 0 ? 0 : random.nextInt(noise))).clamp(0, 255);
      }
      px[(y * w + x) * 4 + 3] = 255;
    }
  }
  return PageColors(px, w, h);
}

void main() {
  // 20 px at the left is .1 of the width, 1 of which stays.
  Matcher cut(double left, double top, double right, double bottom) => predicate<PageCut>(
      (c) => (c.left - left).abs() < 1e-9 && (c.top - top).abs() < 1e-9 && (c.right - right).abs() < 1e-9 && (c.bottom - bottom).abs() < 1e-9,
      'cuts $left, $top, $right, $bottom');
  const drawing = Rect.fromLTRB(20, 30, 170, 240);

  test('white and black borders go, but for a small margin', () {
    expect(borderOf(page(255, {drawing: 90})), cut(.09, .09, .14, .19));
    expect(borderOf(page(0, {drawing: 200})), cut(.09, .09, .14, .19));
  });

  test("a scan's noise is still border", () => expect(borderOf(page(235, {drawing: 90}, noise: 20)), cut(.09, .09, .14, .19)));

  test('a page number in the margin stays, and the sides go', () {
    expect(borderOf(page(255, {drawing: 90, const Rect.fromLTRB(95, 280, 103, 288): 0})), cut(.09, .09, .14, .03));
  });

  test('a drawing up to an edge keeps that side', () {
    expect(borderOf(page(255, {const Rect.fromLTRB(0, 30, 170, 300): 90})), cut(0, .09, .14, 0));
  });

  test('black bars above and below do not hide white sides', () {
    expect(borderOf(page(255, {const Rect.fromLTRB(0, 0, 200, 30): 0, const Rect.fromLTRB(0, 270, 200, 300): 0, const Rect.fromLTRB(20, 30, 180, 270): 90})),
        cut(.09, .09, .09, .09));
  });

  test('never more than a quarter of a side', () {
    expect(borderOf(page(255, {const Rect.fromLTRB(90, 140, 110, 160): 0})), cut(.24, .24, .24, .24));
  });

  test('no border, an uneven one or an empty page: nothing goes', () {
    expect(borderOf(page(90, {const Rect.fromLTRB(0, 0, 100, 300): 160})), noCut);
    expect(borderOf(page(255, {for (var i = 0; i < 20; i++) Rect.fromLTRB(i * 10, 0, i * 10 + 5, 300): 200, drawing: 0})).top, 0);
    expect(borderOf(page(255, const {})), noCut);
  });

  group('trimmed pages', () {
    ReaderSession session({bool two = false, bool rtl = false, List<Size> sizes = const [Size(1000, 1500), Size(1000, 1500)]}) {
      final s = ReaderSession(seriesKey: 's', count: sizes.length)
        ..sizes.addAll(sizes.asMap())
        ..sizesKnown()
        ..trim = true
        ..rtl = rtl;
      return s..layOut(two: two, coverAlone: false, joinStrips: true);
    }

    const a = (left: .1, top: .2, right: .2, bottom: .1), b = (left: .05, top: .1, right: .1, bottom: .2);

    test('are measured without their borders', () {
      final s = session()..cuts[0] = a;
      // 700 x 1050 of it.
      expect(s.fitSize([0], 'width', const Size(700, 900)), const Size(700, 1050));
      expect(s.fitSize([0], 'none', const Size(700, 900)).width, closeTo(700, 1e-6));
      s.trim = false;
      expect(s.fitSize([0], 'width', const Size(700, 900)), const Size(700, 1050));
      expect(s.fitSize([0], 'none', const Size(700, 900)), const Size(1000, 1500));
    });

    test('side by side keep the edges they meet at and lose as much above and below', () {
      final s = session(two: true)..cuts.addAll({0: a, 1: b});
      expect(s.cutOf(0), (left: .1, top: .1, right: 0.0, bottom: .1));
      expect(s.cutOf(1), (left: 0.0, top: .1, right: .1, bottom: .1));
      final right = session(two: true, rtl: true)..cuts.addAll({0: a, 1: b});
      expect(right.cutOf(0), (left: 0.0, top: .1, right: .2, bottom: .1));
      expect(right.cutOf(1), (left: .05, top: .1, right: 0.0, bottom: .1));
    });

    test('joined with a strip stay whole', () {
      final s = session(sizes: const [Size(1000, 1500), Size(1000, 200), Size(1000, 1500)])..cuts.addAll({0: a, 1: b, 2: a});
      expect([s.cutOf(0), s.cutOf(1), s.cutOf(2)], [noCut, noCut, a]);
    });
  });
}
