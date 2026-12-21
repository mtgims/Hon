import 'dart:isolate';
import 'dart:ui' as ui;

import 'package:avif/avif.dart';
import 'package:flutter/foundation.dart';
import 'telemetry.dart';

// AVIF is decoded with libavif everywhere: Flutter on Linux and Windows has none (some sites
// serve nothing else), Android's refuses pages taller than a video frame, and iOS before 16 and
// macOS before 13 have none. Buffers made by [imageBuffer] remember AVIF bytes, and
// [decodeImageBuffer] (Hon's binding decodes every image through it) decodes those with libavif.
final _avif = Expando<Uint8List>('avif');

Future<ui.ImmutableBuffer> imageBuffer(Uint8List bytes) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  if (avifBuilt && isAvif(bytes)) _avif[buffer] = bytes;
  return buffer;
}

/// Like [ui.instantiateImageCodecWithSize], with AVIF from [imageBuffer] decoded by libavif.
Future<ui.Codec> decodeImageBuffer(ui.ImmutableBuffer buffer, {ui.TargetImageSizeCallback? getTargetSize}) {
  final avif = _avif[buffer];
  if (avif == null) return ui.instantiateImageCodecWithSize(buffer, getTargetSize: getTargetSize);
  buffer.dispose();
  return avifCodec(avif, getTargetSize: getTargetSize);
}

// The pixels go to Flutter through a file that lives in memory, which it copies on a worker
// thread; from bytes it copies them on the UI thread, long enough with a tall page to stall it.
// Off for the rest of the run once a file can't be made or opened (old kernels, SELinux, a
// temporary folder Hon can't write to).
@visibleForTesting
var avifViaFile = true;
@visibleForTesting
String Function(AvifFile) avifFilePath = (f) => f.path;

Future<ui.Codec> avifCodec(Uint8List bytes, {ui.TargetImageSizeCallback? getTargetSize}) async {
  final kb = {'kb': bytes.length >> 10};
  if (avifViaFile) {
    final file = await Telemetry.span('avif', () => Isolate.run(() => _decodeToFile(bytes)), kb);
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
  final image = await Telemetry.span('avif', () => Isolate.run(() => _decode(bytes)), kb);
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

AvifImage _decode(Uint8List bytes) => decodeAvif(bytes);
AvifFile? _decodeToFile(Uint8List bytes) => decodeAvifToFile(bytes);

/// An image cache key that may be a page the reader shows. Hon's image cache keeps pages apart
/// from covers: one long strip decoded for the reader filled the whole cache and pushed out every
/// cover, which were then read and decoded again on the way back.
abstract interface class ImageShelf {
  bool get page;
}
