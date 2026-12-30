import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:page_codec/page_codec.dart';

import 'handed.dart';

/// A canvas and rectangles copied onto it from the downloaded picture, in order: source x, y,
/// width, height, then where it goes, and `flip`: mirrored left to right (1), top to bottom (2) or
/// both (3).
class Unscramble {
  final int width, height;
  final List<({int sx, int sy, int w, int h, int dx, int dy, int flip})> pieces;
  const Unscramble(this.width, this.height, this.pieces);

  static const maxSide = 30000, maxPieces = 20000;

  /// From an extension's `unscramble` result for a [srcW]×[srcH] picture. Throws a
  /// [FormatException] saying what's wrong.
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
    final pieces = <({int sx, int sy, int w, int h, int dx, int dy, int flip})>[];
    for (final p in list) {
      if (p is! List || (p.length != 6 && p.length != 7) || p.any((n) => n is! num)) {
        throw const FormatException('Each piece is [sx, sy, width, height, dx, dy] or [sx, sy, width, height, dx, dy, flip]');
      }
      final [sx, sy, w, h, dx, dy, flip] = [for (final n in p) (n as num).toInt(), if (p.length == 6) 0];
      if (flip < 0 || flip > 3) throw FormatException('A piece is mirrored 0 to 3, not $flip');
      if (w <= 0 || h <= 0) continue;
      if (sx < 0 || sy < 0 || sx + w > srcW || sy + h > srcH) {
        throw FormatException('Piece [$sx, $sy, $w, $h] is outside the $srcW×$srcH picture');
      }
      if (dx < 0 || dy < 0 || dx + w > width || dy + h > height) {
        throw FormatException('Piece at [$dx, $dy] size $w×$h is outside the $width×$height page');
      }
      pieces.add((sx: sx, sy: sy, w: w, h: h, dx: dx, dy: dy, flip: flip));
    }
    return Unscramble(width, height, pieces);
  }
}

/// Repeating XOR, how some sites hide their images.
Uint8List xorBytes(Uint8List bytes, Uint8List key) {
  if (key.isEmpty) return bytes;
  final out = Uint8List(bytes.length);
  for (var i = 0; i < bytes.length; i++) {
    out[i] = bytes[i] ^ key[i % key.length];
  }
  return out;
}

/// The page as Hon keeps and shows it. A WebP keeps its pieces where they are, with [plan] in the
/// file for `decodeImageBuffer` to follow: nothing is decoded or saved again to read it. Anything
/// else is put together here, in a background isolate: PNG stays PNG, the rest becomes a
/// high-quality JPEG since the pixels are new either way.
Future<Uint8List> unscramble(Uint8List bytes, Unscramble plan) async {
  if (!pageCodecBuilt || !isWebp(bytes)) return handed(bytes, (b) => _run(b, plan));
  final pieces = Int32List(plan.pieces.length * 7);
  for (final (i, p) in plan.pieces.indexed) {
    pieces.setAll(i * 7, [p.sx, p.sy, p.w, p.h, p.dx, p.dy, p.flip]);
  }
  return arranged(bytes, Arrangement(plan.width, plan.height, pieces));
}

/// [bytes] as a picture other apps read too: a WebP [unscramble] left in pieces is saved whole.
Future<Uint8List> wholePage(Uint8List bytes) async {
  final a = pageCodecBuilt ? arrangementOf(bytes) : null;
  return a == null ? bytes : handed(bytes, (b) => saveArranged(b, a));
}

/// A downloaded page made a picture again, in a background isolate: opened with [key]
/// (`aes128gcm`), cut to [length], then XORed with [xor].
Future<Uint8List> openPage(Uint8List bytes, {Uint8List? key, int? length, Uint8List? xor}) => handed(bytes, (b) {
      if (key != null) b = unseal(b, key);
      if (length != null) b = Uint8List.fromList(Uint8List.sublistView(b, 0, length));
      return xor == null ? b : xorBytes(b, xor);
    });

Uint8List _run(Uint8List bytes, Unscramble plan) {
  final decoder = img.findDecoderForData(bytes) ?? (throw const FormatException('The page is not a picture Hon can read'));
  final src = decoder.decode(bytes, frame: 0) ?? (throw const FormatException('The page is not a picture Hon can read'));
  final png = decoder is img.PngDecoder;
  final out = img.Image(width: plan.width, height: plan.height, numChannels: png ? src.numChannels : 3);
  if (!png) img.fill(out, color: img.ColorRgb8(255, 255, 255));
  for (final p in plan.pieces) {
    var (from, x, y) = (src, p.sx, p.sy);
    if (p.flip != 0) {
      final direction = const [img.FlipDirection.horizontal, img.FlipDirection.vertical, img.FlipDirection.both][p.flip - 1];
      (from, x, y) = (img.flip(img.copyCrop(src, x: x, y: y, width: p.w, height: p.h), direction: direction), 0, 0);
    }
    img.compositeImage(out, from,
        srcX: x, srcY: y, srcW: p.w, srcH: p.h, dstX: p.dx, dstY: p.dy, dstW: p.w, dstH: p.h, blend: img.BlendMode.direct);
  }
  return png ? img.encodePng(out) : img.encodeJpg(out, quality: 95);
}
