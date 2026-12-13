/// AVIF decoding for Linux, Windows and Android, where Flutter's image decoder can't be relied on.
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'src/bindings.dart';

/// Built only where Flutter can't decode AVIF itself.
bool get avifBuilt => Platform.isLinux || Platform.isWindows || Platform.isAndroid;

/// An AVIF or AVIF sequence, by its `ftyp` box's brands.
bool isAvif(Uint8List b) {
  if (b.length < 16 || String.fromCharCodes(b, 4, 8) != 'ftyp') return false;
  final size = min(ByteData.sublistView(b).getUint32(0), min(b.length, 256));
  for (var i = 8; i + 4 <= size; i += 4) {
    if (i == 12) continue; // minor version
    final brand = String.fromCharCodes(b, i, i + 4);
    if (brand == 'avif' || brand == 'avis') return true;
  }
  return false;
}

class AvifImage {
  final int width, height;

  /// Premultiplied RGBA, 8 bits a channel, rows without padding.
  final Uint8List pixels;
  const AvifImage(this.width, this.height, this.pixels);
}

class AvifException implements Exception {
  final String message;
  const AvifException(this.message);
  @override
  String toString() => 'AVIF: $message';
}

/// The first frame. Blocks while it decodes: call it off the UI isolate.
AvifImage decodeAvif(Uint8List bytes, {int maxPixels = 0, int threads = 0}) {
  final t = threads > 0 ? threads : min(4, Platform.numberOfProcessors);
  return using((arena) {
    final data = arena<Uint8>(bytes.length);
    data.asTypedList(bytes.length).setAll(0, bytes);
    final w = arena<Uint32>(), h = arena<Uint32>(), px = arena<Pointer<Uint8>>();
    final r = honAvifDecode(data, bytes.length, maxPixels, t, w, h, px);
    if (r != 0) throw AvifException(honAvifError(r).toDartString());
    try {
      return AvifImage(w.value, h.value, Uint8List.fromList(px.value.asTypedList(w.value * h.value * 4)));
    } finally {
      honAvifFree(px.value);
    }
  });
}

/// Decoded pixels (as [AvifImage.pixels]) in an in-memory file that [path] opens until [close].
class AvifFile {
  final int width, height, _fd;
  const AvifFile._(this.width, this.height, this._fd);

  String get path => '/proc/self/fd/$_fd';
  void close() => honAvifClose(_fd);
}

/// Like [decodeAvif], into an [AvifFile]: Flutter copies a buffer made from a file on a worker
/// thread, and one made from bytes on its UI thread. Null where there are no in-memory files
/// (Windows, kernels before 3.17).
AvifFile? decodeAvifToFile(Uint8List bytes, {int maxPixels = 0, int threads = 0}) {
  final t = threads > 0 ? threads : min(4, Platform.numberOfProcessors);
  return using((arena) {
    final data = arena<Uint8>(bytes.length);
    data.asTypedList(bytes.length).setAll(0, bytes);
    final w = arena<Uint32>(), h = arena<Uint32>(), fd = arena<Int32>();
    final r = honAvifDecodeFile(data, bytes.length, maxPixels, t, w, h, fd);
    if (r == -1) return null;
    if (r != 0) throw AvifException(honAvifError(r).toDartString());
    return AvifFile._(w.value, h.value, fd.value);
  });
}
