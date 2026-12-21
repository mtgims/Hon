import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import '../core/images.dart';

/// Every [ImageProvider] decodes through here, so AVIF works in all of them.
class HonBinding extends WidgetsFlutterBinding {
  static void ensureInitialized() {
    if (!_made) HonBinding();
  }

  static bool _made = false;
  HonBinding() {
    _made = true;
  }

  // Covers are decoded to their box, and the reader holds the pages it shows or preloads, so
  // this bounds only pictures nothing shows any more: Flutter's 100 MB kept that many decoded
  // covers around after every search.
  @override
  ImageCache createImageCache() => super.createImageCache()..maximumSizeBytes = 48 << 20;

  @override
  Future<ui.Codec> instantiateImageCodecWithSize(ui.ImmutableBuffer buffer, {ui.TargetImageSizeCallback? getTargetSize}) =>
      decodeImageBuffer(buffer, getTargetSize: getTargetSize);
}
