import 'dart:isolate';
import 'dart:math' as math;

import 'page_glow.dart' show PageColors;

/// How much of a page is left out at each side, as shares of its width and height.
typedef PageCut = ({double left, double top, double right, double bottom});

const PageCut noCut = (left: 0, top: 0, right: 0, bottom: 0);

/// How wide the copy of a page is that [borderOf] looks at.
const trimWidth = 256;

/// The most taken off one side.
const _most = .25;

/// Left of the border, so a drawing never ends right at the screen's edge.
const _margin = .01;

/// How far a border's pixels may be from its colour: what JPEG leaves around a drawing's edge.
const _noise = 24;

/// The empty border around [page]'s drawing, worked out off the UI thread.
Future<PageCut> findBorder(PageColors page) => Isolate.run(() => borderOf(page));

/// The darkest paper and the lightest black. An even colour in between is as likely a flat part of
/// the drawing.
const _paper = 200, _black = 48;

/// Rows and columns of even paper or black at the sides. A side with anything on it, even a page
/// number, keeps all from there on; a page with nothing on it is left whole.
PageCut borderOf(PageColors page) {
  final w = page.width, h = page.height, px = page.rgba;
  if (w < 16 || h < 16) return noCut;

  /// How many of [lines] are empty from the first on, each looked at between [from] and [to].
  int empty(int lines, int from, int to, int Function(int line, int k) at) {
    final n = to - from, base = [0, 0, 0];
    for (var k = from; k < to; k++) {
      final i = at(0, k);
      for (var c = 0; c < 3; c++) {
        base[c] += px[i + c];
      }
    }
    for (var c = 0; c < 3; c++) {
      base[c] = (base[c] / n).round();
    }
    if (base.any((c) => c < _paper) && base.any((c) => c > _black)) return 0;
    for (var line = 0; line < lines; line++) {
      for (var k = from; k < to; k++) {
        final i = at(line, k);
        for (var c = 0; c < 3; c++) {
          if ((px[i + c] - base[c]).abs() > _noise) return line;
        }
      }
    }
    return lines;
  }

  final top = empty(h, 0, w, (y, x) => (y * w + x) * 4);
  if (top == h) return noCut;
  final bottom = empty(h, 0, w, (y, x) => ((h - 1 - y) * w + x) * 4);
  // Beside the drawing only: a black bar above it says nothing about white sides.
  final left = empty(w, top, h - bottom, (x, y) => (y * w + x) * 4);
  final right = empty(w, top, h - bottom, (x, y) => (y * w + w - 1 - x) * 4);
  double share(int lines, int of) => math.max(0, math.min(lines / of, _most) - _margin);
  return (left: share(left, w), top: share(top, h), right: share(right, w), bottom: share(bottom, h));
}
