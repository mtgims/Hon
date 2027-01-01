import 'dart:io' show Platform;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import '../core/images.dart';
import 'wheel_claims.dart';

/// Every [ImageProvider] decodes through here, so AVIF works in all of them.
class HonBinding extends WidgetsFlutterBinding {
  static void ensureInitialized() {
    if (!_made) HonBinding();
  }

  static bool _made = false;
  HonBinding() {
    _made = true;
  }

  /// Whether Flutter's own animations are cut short, in the place of the system's answer.
  static bool Function()? still;

  @override
  bool get disableAnimations => still?.call() ?? super.disableAnimations;

  final _wheel = WheelClaims();
  @override
  WheelClaims get pointerSignalResolver => _wheel;

  @override
  ImageCache createImageCache() => HonImageCache();

  @override
  Future<ui.Codec> instantiateImageCodecWithSize(ui.ImmutableBuffer buffer, {ui.TargetImageSizeCallback? getTargetSize}) =>
      decodeImageBuffer(buffer, getTargetSize: getTargetSize);
}

/// Covers and the reader's pages on shelves of their own, each with its own room, so pages never
/// push covers out. Covers are decoded to their box, and the reader holds the pages it shows or
/// preloads, so the room bounds only pictures nothing shows any more: Flutter's 100 MB kept that
/// many decoded covers around after every search.
class HonImageCache extends ImageCache {
  HonImageCache() {
    maximumSizeBytes = coverBytes;
    // Light covers are counted for less than they take there, so they're also limited by number.
    if (Platform.isAndroid) maximumSize = androidCovers;
  }

  /// While a computer's reader is open the pages it passed stay decoded: a wheel brings them back
  /// faster than they decode, and a long one takes 50 MB.
  set reading(bool on) => pages.maximumSizeBytes = on && (Platform.isLinux || Platform.isWindows || Platform.isMacOS) ? readBytes : pageBytes;

  static const coverBytes = 48 << 20, pageBytes = 32 << 20, readBytes = 256 << 20;
  static const androidCovers = 120;
  final pages = ImageCache()..maximumSizeBytes = pageBytes;

  static bool _page(Object key) => key is ImageShelf && key.page;

  @override
  ImageStreamCompleter? putIfAbsent(Object key, ImageStreamCompleter Function() loader, {ImageErrorListener? onError}) =>
      _page(key) ? pages.putIfAbsent(key, loader, onError: onError) : super.putIfAbsent(key, loader, onError: onError);

  @override
  bool evict(Object key, {bool includeLive = true}) =>
      _page(key) ? pages.evict(key, includeLive: includeLive) : super.evict(key, includeLive: includeLive);

  @override
  ImageCacheStatus statusForKey(Object key) => _page(key) ? pages.statusForKey(key) : super.statusForKey(key);

  @override
  bool containsKey(Object key) => _page(key) ? pages.containsKey(key) : super.containsKey(key);

  @override
  void clear() {
    pages.clear();
    super.clear();
  }

  @override
  void clearLiveImages() {
    pages.clearLiveImages();
    super.clearLiveImages();
  }

  @override
  int get currentSize => super.currentSize + pages.currentSize;
  @override
  int get currentSizeBytes => super.currentSizeBytes + pages.currentSizeBytes;
  @override
  int get liveImageCount => super.liveImageCount + pages.liveImageCount;
  @override
  int get pendingImageCount => super.pendingImageCount + pages.pendingImageCount;
}
