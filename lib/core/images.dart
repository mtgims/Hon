import 'dart:ffi' show AllocatorAlloc, Uint8, Uint8Pointer;
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:avif/avif.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:page_codec/page_codec.dart';

import 'handed.dart';
import 'pieced_image.dart';
import 'telemetry.dart';

// AVIF is decoded with libavif everywhere: Flutter on Linux and Windows has none (some sites
// serve nothing else), Android's refuses pages taller than a video frame, and iOS before 16 and
// macOS before 13 have none. A WebP whose pieces a site shuffled is decoded and put together with
// page_codec. Buffers made by [imageBuffer] remember the bytes of both, and [decodeImageBuffer]
// (Hon's binding decodes every image through it) decodes those here.
final _own = Expando<Uint8List>('decoded by Hon');

Future<ui.ImmutableBuffer> imageBuffer(Uint8List bytes) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  if (!avifBuilt) return buffer;
  final avif = isAvif(bytes), arrangement = arrangementOf(bytes);
  if (avif || arrangement != null) _own[buffer] = bytes;
  final size = avif ? avifSize(bytes) : arrangement != null ? (arrangement.width, arrangement.height) : pictureSize(bytes);
  if (size != null && math.max(size.$1, size.$2) > _least) _long[buffer] = (bytes, size.$1, size.$2);
  if (size != null && isPng(bytes) && size.$1 * size.$2 > _largePng) _large[buffer] = (bytes, size.$1, size.$2);
  return buffer;
}

/// Like [ui.instantiateImageCodecWithSize], with what [imageBuffer] kept decoded by Hon.
Future<ui.Codec> decodeImageBuffer(ui.ImmutableBuffer buffer, {ui.TargetImageSizeCallback? getTargetSize}) {
  final own = _own[buffer];
  if (own == null) return ui.instantiateImageCodecWithSize(buffer, getTargetSize: getTargetSize);
  buffer.dispose();
  return _ownCodec(own, getTargetSize: getTargetSize);
}

// The pixels go to Flutter through a file that lives in memory, which it copies on a worker
// thread; from bytes it copies them on the UI thread, long enough with a tall page to stall it.
// Off for the rest of the run once a file can't be made or opened (old kernels, SELinux, a
// temporary folder Hon can't write to).
@visibleForTesting
var avifViaFile = true;
@visibleForTesting
String Function(AvifFile) avifFilePath = (f) => f.path;

Future<ui.Codec> _ownCodec(Uint8List bytes, {ui.TargetImageSizeCallback? getTargetSize}) async {
  final kb = {'kb': bytes.length >> 10}, what = isAvif(bytes) ? 'avif' : 'arranged';
  if (avifViaFile) {
    final file = await Telemetry.span(what, () => handed(bytes, _decodeToFile), kb);
    if (file != null) {
      ui.ImmutableBuffer? pixels;
      try {
        pixels = await ui.ImmutableBuffer.fromFilePath(avifFilePath(file));
      } on Exception {
        // Not allowed to open it here: decoded again below, the old way.
      } finally {
        file.close();
      }
      if (pixels != null) return _codec(pixels, file.width, file.height, getTargetSize);
    }
    avifViaFile = false;
  }
  final image = await Telemetry.span(what, () => handed(bytes, _decode), kb);
  return _codec(await ui.ImmutableBuffer.fromUint8List(image.pixels), image.width, image.height, getTargetSize);
}

Future<ui.Codec> _codec(ui.ImmutableBuffer pixels, int width, int height, ui.TargetImageSizeCallback? getTargetSize) async {
  final descriptor = ui.ImageDescriptor.raw(pixels, width: width, height: height, pixelFormat: ui.PixelFormat.rgba8888);
  try {
    final size = getTargetSize?.call(width, height) ?? const ui.TargetImageSize();
    return await descriptor.instantiateCodec(targetWidth: size.width, targetHeight: size.height);
  } finally {
    pixels.dispose();
  }
}

AvifImage _decode(Uint8List bytes) {
  final a = arrangementOf(bytes);
  if (a == null) return decodeAvif(bytes);
  return using((arena) {
    final length = a.width * a.height * 4, pixels = arena<Uint8>(length);
    decodeArranged(bytes, a, pixels, length);
    return AvifImage(a.width, a.height, Uint8List.fromList(pixels.asTypedList(length)));
  }, malloc);
}

AvifFile? _decodeToFile(Uint8List bytes) {
  final a = arrangementOf(bytes);
  if (a == null) return decodeAvifToFile(bytes);
  return pixelFile(a.width, a.height, (file) => decodeArrangedToFile(bytes, a, file));
}

/// Graphics chips hold pictures at least this long, and the best of them [_most].
const _least = 4096, _most = 16384;

/// How long a side the graphics chip holds: Flutter shrinks a longer one to that as it decodes it,
/// and only that side, so the picture is squashed. It doesn't say what the limit is. Pieces take
/// longer than one picture, so they're only for what's over it.
@visibleForTesting
Future<int>? longest;

Future<int> _findLongest() async {
  try {
    final codec = await _codec(await ui.ImmutableBuffer.fromUint8List(Uint8List(_most * 4)), 1, _most, null);
    final image = (await codec.getNextFrame()).image, height = image.height;
    image.dispose();
    codec.dispose();
    return height;
  } on Exception {
    return _most;
  }
}

/// How tall a piece is drawn, and how much of the ones beside it it has too.
const _piece = 2048, _shared = 16;

/// How many pixels a page in pieces can have, in its file and as drawn; and how many rows, each
/// piece being an open file.
const _mostRead = 1 << 26, _mostDrawn = 1 << 25, _mostRows = 1 << 17;

final _long = Expando<(Uint8List, int, int)>('longer than a chip may hold');

/// [getTargetSize] for the picture in [buffer], from [imageBuffer]: no longer than the graphics
/// chip holds, and then still in its shape.
Future<ui.TargetImageSizeCallback> inShape(ui.ImmutableBuffer buffer, ui.TargetImageSizeCallback getTargetSize) async {
  final kept = _long[buffer];
  if (kept == null) return getTargetSize;
  (int, int) asked(int w, int h) => switch (getTargetSize(w, h)) { final s => (s.width ?? w, s.height ?? h) };
  final (w, h) = asked(kept.$2, kept.$3);
  if (math.max(w, h) <= _least) return getTargetSize;
  final most = await (longest ??= _findLongest());
  return (width, height) {
    final (w, h) = asked(width, height);
    final scale = math.min(1, most / math.max(w, h));
    return ui.TargetImageSize(width: math.max(1, (w * scale).floor()), height: math.max(1, (h * scale).floor()));
  };
}

/// More pixels than this make a PNG a large one.
const _largePng = 1 << 21;

final _large = Expando<(Uint8List, int, int)>('a large PNG');

/// The picture in [buffer] shrunk while it's read, when it's a large PNG of which a quarter of the
/// pixels or fewer are asked for: Flutter reads other formats at about the size they're drawn, but
/// a PNG whole, into graphics memory too. Null for any other, and for one that can't be read
/// here: [buffer] is then as it was.
Future<ui.Codec?> decodeShrunk(ui.ImmutableBuffer buffer, ui.TargetImageSizeCallback getTargetSize) async {
  final kept = _large[buffer];
  if (kept == null) return null;
  final (bytes, w, h) = kept;
  final size = getTargetSize(w, h), width = size.width ?? w, height = size.height ?? h;
  if (width * height * 4 > w * h || width > w || height > h) return null;
  final pixels = await Telemetry.span('shrunk', () => handed(bytes, (b) => _shrink(b, w, h, width, height)), {'kb': bytes.length >> 10});
  if (pixels == null) return null;
  buffer.dispose();
  return _codec(await ui.ImmutableBuffer.fromUint8List(pixels), width, height, null);
}

Uint8List? _shrink(Uint8List png, int width, int height, int toWidth, int toHeight) {
  try {
    return shrinkPng(png, width, height, toWidth, toHeight);
  } on PageCodecException {
    return null;
  }
}

/// The picture in [buffer] in pieces, when it's drawn taller than [longest] at the size asked for.
/// Null for any other, and for one that can't be read here: [buffer] is then as it was.
Future<ui.Codec?> decodeInPieces(ui.ImmutableBuffer buffer, ui.TargetImageSizeCallback getTargetSize) async {
  final kept = _long[buffer];
  if (kept == null || !avifViaFile) return null;
  final (bytes, w, h) = kept;
  final pixels = w * h;
  if (pixels == 0 || pixels > _mostRead || h > _mostRows) return null;
  final scale = math.min((getTargetSize(w, h).height ?? h) / h, math.sqrt(_mostDrawn / pixels));
  if (h * scale <= _least || h * scale <= await (longest ??= _findLongest())) return null;
  final each = (_piece / scale).floor(), more = (_shared / scale).ceil();
  final rows = [for (var y = 0; y < h; y += each) (math.max(0, y - more), math.min(h, y + each + more))];
  final files = await Telemetry.span('tall', () => handed(bytes, (b) => _split(b, w, h, rows)), {'kb': bytes.length >> 10, 'rows': h});
  if (files == null) return null;
  final pieces = <ImagePiece>[], open = {...files};
  int drawn(int file) => math.max(1, (file * scale).round());
  try {
    for (final (i, file) in files.indexed) {
      final codec = await _codec(await ui.ImmutableBuffer.fromFilePath(avifFilePath(file)), file.width, file.height,
          scale == 1 ? null : (w, h) => ui.TargetImageSize(width: drawn(w), height: drawn(h)));
      file.close();
      open.remove(file);
      final image = (await codec.getNextFrame()).image;
      codec.dispose();
      final (from, to) = rows[i];
      pieces.add(ImagePiece(image, from: from * scale, to: to * scale, top: i * each * scale));
    }
  } on Exception {
    for (final p in pieces) {
      p.image.dispose();
    }
    return null;
  } finally {
    for (final f in open) {
      f.close();
    }
  }
  buffer.dispose();
  return PiecedCodec(PiecedImage(drawn(w), drawn(h), pieces));
}

/// Files with [rows] of the page each; null when it isn't one that can be read here, or they can't
/// be made.
List<AvifFile>? _split(Uint8List bytes, int width, int height, List<(int, int)> rows) {
  final files = <AvifFile>[];
  var done = false;
  try {
    for (final (from, to) in rows) {
      final file = emptyPixelFile(width, to - from);
      if (file == null) return null;
      files.add(file);
    }
    final own = isAvif(bytes) || arrangementOf(bytes) != null, page = own ? _decode(bytes) : null;
    if (page != null && (page.width != width || page.height != height)) return null;
    splitPage(page?.pixels ?? bytes, width, height, [for (final f in files) f.file], rows, raw: own);
    done = true;
    return files;
  } on PageCodecException {
    return null;
  } on AvifException {
    return null;
  } finally {
    if (!done) {
      for (final f in files) {
        f.close();
      }
    }
  }
}

/// An image cache key that may be a page the reader shows. Hon's image cache keeps pages apart
/// from covers: one long strip decoded for the reader filled the whole cache and pushed out every
/// cover, which were then read and decoded again on the way back.
abstract interface class ImageShelf {
  bool get page;
}
