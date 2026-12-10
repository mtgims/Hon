import 'dart:io';
import 'dart:isolate';
import 'dart:ui' as ui;

import 'package:avif/avif.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'telemetry.dart';

// Flutter on Linux and Windows has no AVIF decoder (some sites serve nothing else). Buffers
// made by [imageBuffer] remember AVIF bytes, and [HonBinding] decodes those with libavif.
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

Future<ui.Codec> avifCodec(Uint8List bytes, {ui.TargetImageSizeCallback? getTargetSize}) async {
  final image = await Telemetry.span('avif', () => Isolate.run(() => _decode(bytes)), {'kb': bytes.length >> 10});
  final pixels = await ui.ImmutableBuffer.fromUint8List(image.pixels);
  final descriptor =
      ui.ImageDescriptor.raw(pixels, width: image.width, height: image.height, pixelFormat: ui.PixelFormat.rgba8888);
  try {
    final size = getTargetSize?.call(image.width, image.height) ?? const ui.TargetImageSize();
    return await descriptor.instantiateCodec(targetWidth: size.width, targetHeight: size.height);
  } finally {
    pixels.dispose();
  }
}

AvifImage _decode(Uint8List bytes) => decodeAvif(bytes);

/// Every [ImageProvider] decodes through here, so AVIF works in all of them.
class HonBinding extends WidgetsFlutterBinding {
  static void ensureInitialized() {
    if (!_made) HonBinding();
  }

  static bool _made = false;
  HonBinding() {
    _made = true;
  }

  @override
  Future<ui.Codec> instantiateImageCodecWithSize(ui.ImmutableBuffer buffer, {ui.TargetImageSizeCallback? getTargetSize}) =>
      decodeImageBuffer(buffer, getTargetSize: getTargetSize);
}

/// A page file read into memory, for AVIF where Flutter can't open it by path.
@immutable
class AvifFileImage extends ImageProvider<AvifFileImage> {
  final String path;
  const AvifFileImage(this.path);

  static bool wanted(File f) => avifBuilt && f.path.toLowerCase().endsWith('.avif');

  @override
  Future<AvifFileImage> obtainKey(ImageConfiguration c) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(AvifFileImage key, ImageDecoderCallback decode) => MultiFrameImageStreamCompleter(
      codec: File(path).readAsBytes().then(imageBuffer).then(decode), scale: 1, debugLabel: path);

  @override
  bool operator ==(Object other) => other is AvifFileImage && other.path == path;
  @override
  int get hashCode => path.hashCode;
}
