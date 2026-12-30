import 'dart:ffi' show AllocatorAlloc, Uint8, Uint8Pointer;
import 'dart:ui' as ui;

import 'package:avif/avif.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:page_codec/page_codec.dart';

import 'handed.dart';
import 'telemetry.dart';

// AVIF is decoded with libavif everywhere: Flutter on Linux and Windows has none (some sites
// serve nothing else), Android's refuses pages taller than a video frame, and iOS before 16 and
// macOS before 13 have none. A WebP whose pieces a site shuffled is decoded and put together with
// page_codec. Buffers made by [imageBuffer] remember the bytes of both, and [decodeImageBuffer]
// (Hon's binding decodes every image through it) decodes those here.
final _own = Expando<Uint8List>('decoded by Hon');

Future<ui.ImmutableBuffer> imageBuffer(Uint8List bytes) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  if (avifBuilt && (isAvif(bytes) || arrangementOf(bytes) != null)) _own[buffer] = bytes;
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

/// An image cache key that may be a page the reader shows. Hon's image cache keeps pages apart
/// from covers: one long strip decoded for the reader filled the whole cache and pushed out every
/// cover, which were then read and decoded again on the way back.
abstract interface class ImageShelf {
  bool get page;
}
