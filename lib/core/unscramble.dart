import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// How to put a scrambled page back together: a canvas, and rectangles copied onto it from the
/// downloaded picture, in order. A rectangle is source x, y, width, height, then where it goes.
class Unscramble {
  final int width, height;
  final List<({int sx, int sy, int w, int h, int dx, int dy})> pieces;
  const Unscramble(this.width, this.height, this.pieces);

  static const maxSide = 30000, maxPieces = 20000;

  /// From what an extension's `unscramble` returned, for a picture of [srcW]×[srcH]. Throws a
  /// [FormatException] that says what is wrong.
  factory Unscramble.parse(Object? raw, int srcW, int srcH) {
    if (raw is! Map) throw const FormatException('unscramble must return {pieces: [[sx, sy, w, h, dx, dy], …]}');
    int side(Object? v, int fallback, String what) {
      if (v == null) return fallback;
      if (v is! num || v < 1 || v > maxSide) throw FormatException('$what must be 1 to $maxSide');
      return v.toInt();
    }

    final width = side(raw['width'], srcW, 'width'), height = side(raw['height'], srcH, 'height');
    final list = raw['pieces'];
    if (list is! List) throw const FormatException('unscramble returned no pieces');
    if (list.length > maxPieces) throw FormatException('More than $maxPieces pieces');
    final pieces = <({int sx, int sy, int w, int h, int dx, int dy})>[];
    for (final p in list) {
      if (p is! List || p.length != 6 || p.any((n) => n is! num)) {
        throw const FormatException('Each piece is [sx, sy, width, height, dx, dy]');
      }
      final [sx, sy, w, h, dx, dy] = [for (final n in p) (n as num).toInt()];
      if (w <= 0 || h <= 0) continue;
      if (sx < 0 || sy < 0 || sx + w > srcW || sy + h > srcH) {
        throw FormatException('Piece [$sx, $sy, $w, $h] is outside the $srcW×$srcH picture');
      }
      if (dx < 0 || dy < 0 || dx + w > width || dy + h > height) {
        throw FormatException('Piece at [$dx, $dy] size $w×$h is outside the $width×$height page');
      }
      pieces.add((sx: sx, sy: sy, w: w, h: h, dx: dx, dy: dy));
    }
    return Unscramble(width, height, pieces);
  }
}

/// Width and height from the file's header, without decoding it.
({int width, int height})? imageSize(Uint8List bytes) {
  final info = img.findDecoderForData(bytes)?.startDecode(bytes);
  return info == null || info.width <= 0 ? null : (width: info.width, height: info.height);
}

/// [bytes] XORed with [key], repeated: how some sites hide their images.
Uint8List xorBytes(Uint8List bytes, Uint8List key) {
  if (key.isEmpty) return bytes;
  final out = Uint8List(bytes.length);
  for (var i = 0; i < bytes.length; i++) {
    out[i] = bytes[i] ^ key[i % key.length];
  }
  return out;
}

/// Puts the page together in a background isolate. PNG stays PNG (lossless); anything else
/// becomes a high-quality JPEG, since the pixels are new either way.
Future<Uint8List> unscramble(Uint8List bytes, Unscramble plan) => Isolate.run(() => _run(bytes, plan));

Uint8List _run(Uint8List bytes, Unscramble plan) {
  final decoder = img.findDecoderForData(bytes) ?? (throw const FormatException('The page is not a picture Hon can read'));
  final src = decoder.decode(bytes, frame: 0) ?? (throw const FormatException('The page is not a picture Hon can read'));
  final png = decoder is img.PngDecoder;
  final out = img.Image(width: plan.width, height: plan.height, numChannels: png ? src.numChannels : 3);
  if (!png) img.fill(out, color: img.ColorRgb8(255, 255, 255));
  for (final p in plan.pieces) {
    img.compositeImage(out, src,
        srcX: p.sx, srcY: p.sy, srcW: p.w, srcH: p.h, dstX: p.dx, dstY: p.dy, dstW: p.w, dstH: p.h, blend: img.BlendMode.direct);
  }
  return png ? img.encodePng(out) : img.encodeJpg(out, quality: 95);
}
