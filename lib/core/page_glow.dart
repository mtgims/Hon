import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'cover_colors.dart';

/// A page's picture, small: four bytes a pixel, straight alpha.
class PageColors {
  final Uint8List rgba;
  final int width, height;
  PageColors(this.rgba, this.width, this.height);

  /// Black and white, or nearly: its own colours would give a plain grey.
  late final bool grey = coverSeed(rgba) == null;
}

/// How a glow is toned: darkened for a dark reader or lightened for a light one, so the text over
/// it reads on any page; a grey page takes [tint] (0xRRGGBB).
typedef GlowTone = ({bool light, int? tint});

/// A glow's width and height in pixels: it is drawn many times larger, and has nothing finer.
const glowSize = 72;

/// [washBetween] two chapters, [above]'s edge and [below]'s, worked out off the UI thread.
Future<List<Uint8List>> glowsBetween(PageColors above, PageColors below, GlowTone tone) =>
    Isolate.run(() => [washBetween(above, below, tone), edgeGlow(above, tone, top: false), edgeGlow(below, tone, top: true)]);

/// [washBehind] a page, worked out off the UI thread.
Future<List<Uint8List>> glowsBehind(PageColors page, GlowTone tone) => Isolate.run(() => [washBehind(page, tone)]);

/// What lies between two chapters: the colours around [above]'s end turning into those around
/// [below]'s start, clear at the top and the bottom. Premultiplied, [glowSize] square.
Uint8List washBetween(PageColors above, PageColors below, GlowTone tone) {
  final a = _Field.of(above, fromEnd: true, tone: tone), b = _Field.of(below, fromEnd: false, tone: tone);
  return _paint((x, y) {
    final mix = _ease((y - .35) / .3);
    return (a.at(x, y), b.at(x, y), mix, _ease(y / .32) * _ease((1 - y) / .32));
  });
}

/// [page]'s colours all over, for behind it.
Uint8List washBehind(PageColors page, GlowTone tone) {
  final f = _Field.of(page, fromEnd: false, tone: tone);
  return _paint((x, y) {
    final c = f.at(x, y);
    return (c, c, 0, 1);
  });
}

/// How far past the page's sides an [edgeGlow] reaches, in page widths, and how much of its height
/// lies behind the page.
const edgeSides = .14, edgeBehind = .3;

/// [page]'s colours running on past its bottom edge (its top one with [top]), as if mirrored there,
/// and gone at the far end. Premultiplied, [glowSize] square.
Uint8List edgeGlow(PageColors page, GlowTone tone, {required bool top}) {
  final f = _Field.of(page, fromEnd: !top, tone: tone, reach: .4);
  const side = edgeSides / (1 + 2 * edgeSides);
  return _paint((x, y) {
    // How far out from the edge, from 0 there to 1 at the far end; below 0 behind the page.
    final out = ((top ? 1 - y : y) - edgeBehind) / (1 - edgeBehind), into = out.clamp(0.0, 1.0);
    final c = f.at((x - side) / (1 - 2 * side), top ? into : 1 - into);
    final sides = _ease(x / (2 * side)) * _ease((1 - x) / (2 * side));
    return (c, c, 0, (out < 0 ? _ease(1 + out * (1 - edgeBehind) / edgeBehind) : _ease(1 - out)) * sides);
  });
}

double _ease(double v) {
  final t = v.clamp(0.0, 1.0);
  return t * t * (3 - 2 * t);
}

typedef _Rgb = (double, double, double);

Uint8List _paint((_Rgb, _Rgb, double, double) Function(double x, double y) at) {
  final out = Uint8List(glowSize * glowSize * 4);
  var i = 0;
  for (var y = 0; y < glowSize; y++) {
    for (var x = 0; x < glowSize; x++) {
      final (a, b, mix, alpha) = at((x + .5) / glowSize, (y + .5) / glowSize);
      out[i++] = ((a.$1 + (b.$1 - a.$1) * mix) * alpha).round();
      out[i++] = ((a.$2 + (b.$2 - a.$2) * mix) * alpha).round();
      out[i++] = ((a.$3 + (b.$3 - a.$3) * mix) * alpha).round();
      out[i++] = (255 * alpha).round();
    }
  }
  return out;
}

/// The part of a page near one end as a few averaged colours, read with a smooth curve between
/// them: as good as a wide blur, without one.
class _Field {
  static const _cols = 8, _rows = 6;
  final Float64List _c;
  _Field._(this._c);

  factory _Field.of(PageColors p, {required bool fromEnd, required GlowTone tone, double reach = 1.4}) {
    final rows = math.min(p.height, math.max(1, (p.width * reach).round())), from = fromEnd ? p.height - rows : 0;
    final c = Float64List(_cols * _rows * 3);
    for (var r = 0; r < _rows; r++) {
      final y0 = from + r * rows ~/ _rows, y1 = math.max(y0 + 1, from + (r + 1) * rows ~/ _rows);
      for (var k = 0; k < _cols; k++) {
        final x0 = k * p.width ~/ _cols, x1 = math.max(x0 + 1, (k + 1) * p.width ~/ _cols);
        var (red, green, blue, seen) = (0.0, 0.0, 0.0, 0.0);
        for (var y = y0; y < y1; y++) {
          for (var x = x0; x < x1; x++) {
            final i = (y * p.width + x) * 4, r0 = p.rgba[i], g0 = p.rgba[i + 1], b0 = p.rgba[i + 2];
            // The colourful spots count most: averaged evenly, white paper and black ink win and
            // every page glows grey.
            final a = p.rgba[i + 3] / 255 * (.06 + (math.max(r0, math.max(g0, b0)) - math.min(r0, math.min(g0, b0))) / 255);
            red += r0 * a;
            green += g0 * a;
            blue += b0 * a;
            seen += a;
          }
        }
        final (r1, g1, b1) = seen == 0 ? (0.0, 0.0, 0.0) : _toned(red / seen, green / seen, blue / seen, p.grey, tone);
        final at = (r * _cols + k) * 3;
        c[at] = r1;
        c[at + 1] = g1;
        c[at + 2] = b1;
      }
    }
    return _Field._(c);
  }

  static _Rgb _toned(double r, double g, double b, bool grey, GlowTone tone) {
    if (tone.tint case final t? when grey) {
      r += ((t >> 16 & 255) - r) * .6;
      g += ((t >> 8 & 255) - g) * .6;
      b += ((t & 255) - b) * .6;
    }
    final mean = .299 * r + .587 * g + .114 * b;
    // No brighter than white text reads on.
    final dim = math.min(.75, 105 / math.max(mean, 1));
    double on(double v) {
      final vivid = (mean + (v - mean) * 1.15).clamp(0.0, 255.0);
      return tone.light ? vivid + (255 - vivid) * .6 : vivid * dim;
    }

    return (on(r), on(g), on(b));
  }

  /// The colour at [x], [y] (0 to 1), by a cubic B-spline over the averages.
  _Rgb at(double x, double y) {
    final fx = x.clamp(0.0, 1.0) * _cols - .5, fy = y.clamp(0.0, 1.0) * _rows - .5;
    final ix = fx.floor(), iy = fy.floor();
    var (r, g, b) = (0.0, 0.0, 0.0);
    for (var j = -1; j <= 2; j++) {
      final wy = _weight(fy - (iy + j)), row = (iy + j).clamp(0, _rows - 1) * _cols;
      for (var i = -1; i <= 2; i++) {
        final w = wy * _weight(fx - (ix + i)), k = (row + (ix + i).clamp(0, _cols - 1)) * 3;
        r += _c[k] * w;
        g += _c[k + 1] * w;
        b += _c[k + 2] * w;
      }
    }
    return (r, g, b);
  }

  static double _weight(double d) {
    final t = d.abs();
    if (t >= 2) return 0;
    return t < 1 ? 2 / 3 - t * t + t * t * t / 2 : (2 - t) * (2 - t) * (2 - t) / 6;
  }
}
