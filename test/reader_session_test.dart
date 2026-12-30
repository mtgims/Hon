import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:hon/core/reader_session.dart';

void main() {
  const page = Size(1500, 2100), strip = Size(1500, 100);

  test('opens on the asked page, kept inside the chapter', () {
    expect(ReaderSession(seriesKey: 'a', count: 10, start: 4).page, 4);
    expect(ReaderSession(seriesKey: 'a', count: 10, start: 40).page, 9);
    expect(ReaderSession(seriesKey: 'a', count: 0, start: 3).page, 0);
  });

  test('a page turns only to another page in the chapter', () {
    final s = ReaderSession(seriesKey: 'a', count: 3);
    expect(s.turnTo(0), isFalse, reason: 'already there');
    expect(s.turnTo(3), isFalse);
    expect(s.turnTo(-1), isFalse);
    expect(s.turnTo(2), isTrue);
    expect(s.page, 2);
  });

  test('a strip measured after its page joins it, and moves the spreads after it', () {
    final s = ReaderSession(seriesKey: 'a', count: 5)..layOut(two: true, coverAlone: true, joinStrips: true);
    expect(s.spreads, [[0], [1, 2], [3, 4]]);
    s
      ..measured(1, page)
      ..measured(2, strip);
    expect(s.measured(2, strip), isFalse, reason: 'known already');
    expect(s.layOut(two: true, coverAlone: true, joinStrips: true), isTrue);
    expect(s.spreads, [[0], [1, 2, 3], [4]]);
    expect(s.spreadOf(3), 1);
    expect(s.layOut(two: true, coverAlone: true, joinStrips: true), isFalse, reason: 'nothing changed');
    s.layOut(two: true, coverAlone: true, joinStrips: false);
    expect(s.spreads, [[0], [1, 2], [3, 4]], reason: 'Join strips off');
  });

  test('a page with its strip fills the width as one picture', () {
    final s = ReaderSession(seriesKey: 'a', count: 3)
      ..measured(0, page)
      ..measured(1, strip);
    expect(s.groupsOf([0, 1, 2], joinStrips: true), [[0, 1], [2]]);
    // 2100/1500 + 100/1500 = 1.4667 of the width, so 1100 px on a 750 px wide screen.
    final fit = s.fitSize([0, 1], 'width', const Size(750, 1000));
    expect(fit.width, 750);
    expect(fit.height, closeTo(1100, .01));
    expect(s.fitSize([2], 'width', const Size(750, 1000)), const Size(750, 1000), reason: 'not loaded yet');
    expect(s.fitSize([0], 'original', const Size(750, 1000)), const Size(1500, 2100));
  });

  test('a page taller than the screen in Fit width scrolls before turning, in vertical mode only along its height', () {
    final s = ReaderSession(seriesKey: 'a', count: 2)
      ..measured(0, page)
      ..layOut(two: false, coverAlone: false, joinStrips: true);
    const view = Size(750, 1000);
    expect(s.overflows(fit: 'width', mode: 'vertical', view: view, joinStrips: true), isTrue, reason: '1050 high');
    expect(s.overflows(fit: 'width', mode: 'ltr', view: view, joinStrips: true), isFalse, reason: 'exactly as wide');
    expect(s.overflows(fit: 'contain', mode: 'vertical', view: view, joinStrips: true), isFalse);
  });

  test('continuous mode lays pages out by their shape, A4 until they load', () {
    final s = ReaderSession(seriesKey: 'a', count: 3)..measured(0, const Size(800, 2400));
    const l = (viewWidth: 400.0, maxWidth: 100.0, wideFull: true, gap: 10.0, zoom: 1.0);
    // Page 0: 400 * 3 + 10 = 1210. Page 1 (A4): 400 * 1.414 + 10 = 575.6.
    expect(s.extent(0, l), 1210);
    expect(s.extent(1, l), closeTo(575.6, .001));
    const half = (viewWidth: 400.0, maxWidth: 50.0, wideFull: true, gap: 10.0, zoom: 2.0);
    expect(s.extent(0, half), 1220, reason: '(200 * 3 + 10) * 2');
  });

  test('a drawing wider than the pages around it is wide; pages cut short or all wide are not', () {
    const page = Size(800, 1200), drawing = Size(1600, 1200);
    Set<int> wide(List<Size> s) => wideOf(s.asMap(), s.length);
    expect(wide([page, page, drawing, page]), {2});
    expect(wide([page, page, page, drawing, drawing, page, page, page]), {3, 4}, reason: 'two in a row');
    expect(wide([drawing, page, page]), {0});
    expect(wide([page, const Size(1040, 700), page]), {1}, reason: '1.3 times as wide');
    expect(wide([page, const Size(1039, 700), page]), isEmpty);
    expect(wide([for (var i = 0; i < 5; i++) const Size(800, 400)]), isEmpty, reason: 'a strip cut short');
    expect(wide([page, const Size(1600, 2400), page]), isEmpty, reason: 'a bigger scan, not wider than tall');
    expect(wide([drawing, drawing, drawing]), isEmpty);
    expect(wideOf({3: drawing}, 6), isEmpty, reason: 'the pages around it are not known yet');
  });

  test('continuous mode gives a wide drawing the full width, unless turned off', () {
    final s = ReaderSession(seriesKey: 'a', count: 3)
      ..measured(0, const Size(800, 1200))
      ..measured(1, const Size(1600, 800))
      ..measured(2, const Size(800, 1200));
    const on = (viewWidth: 1000.0, maxWidth: 50.0, wideFull: true, gap: 10.0, zoom: 1.0);
    const off = (viewWidth: 1000.0, maxWidth: 50.0, wideFull: false, gap: 10.0, zoom: 1.0);
    expect([for (var i = 0; i < 3; i++) s.extent(i, on)], [760, 510, 760]);
    expect([for (var i = 0; i < 3; i++) s.extent(i, off)], [760, 260, 760]);
  });

  test('pages ahead are loaded and measured once each', () {
    final s = ReaderSession(seriesKey: 'a', count: 20, start: 5);
    expect(s.ahead(3).toList(), [6, 7, 8]);
    expect(s.toMeasure(2), [4, 5, 6, 7, 8, 9, 10, 11], reason: 'one back, at least 6 ahead');
    expect(s.toMeasure(2), isEmpty, reason: 'still being measured');
    s
      ..measureDone(6)
      ..measured(7, page)
      ..measureDone(7);
    expect(s.toMeasure(2), [6], reason: '7 is known');
    final end = ReaderSession(seriesKey: 'a', count: 4, start: 3);
    expect(end.ahead(3).toList(), isEmpty);
    expect(end.toMeasure(5), [2, 3]);
  });

  test('the next chapter of a series opens as the first was found and zoomed out', () {
    final first = ReaderSession(seriesKey: 'tall', count: 1);
    expect(first.tall, isNull);
    first
      ..decideShape(const Size(800, 2400))
      ..zoomedTo(.6);
    final next = ReaderSession(seriesKey: 'tall', count: 1);
    expect(next.tall, isTrue);
    expect(next.keptZoom, .6);
    next.zoomedTo(2);
    expect(ReaderSession(seriesKey: 'tall', count: 1).keptZoom, .6, reason: 'zooming in isn\'t kept');
    next.zoomedTo(1);
    expect(ReaderSession(seriesKey: 'tall', count: 1).keptZoom, isNull);
    expect((ReaderSession(seriesKey: 'wide', count: 1)..decideShape(const Size(2000, 1400))).tall, isFalse);
  });
}
