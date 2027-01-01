/// AVIF decoding for every platform Hon runs on, where Flutter's image decoder can't be relied on.
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'src/bindings.dart';

/// Built where Hon runs; not on Fuchsia or the web.
bool get avifBuilt => Platform.isLinux || Platform.isWindows || Platform.isAndroid || Platform.isIOS || Platform.isMacOS;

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

/// The biggest size [b]'s first boxes say one of its pictures has: the page's, whose parts and
/// thumbnail are smaller. Null when they say none.
(int, int)? avifSize(Uint8List b) {
  final d = ByteData.sublistView(b);
  (int, int)? size;
  for (var i = 4; i + 16 <= min(b.length, 1 << 14); i++) {
    if (d.getUint32(i) != 0x69737065) continue; // ispe
    final w = d.getUint32(i + 8), h = d.getUint32(i + 12);
    if (size == null || w * h > size.$1 * size.$2) size = (w, h);
  }
  return size;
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

/// Decoded pixels (as [AvifImage.pixels]) in a file that lives in memory, which [path] opens
/// until [close]; on Windows it's deleted then.
class AvifFile {
  final int width, height;

  /// Its descriptor, or its HANDLE on Windows.
  final int file;
  final String path;
  const AvifFile._(this.width, this.height, this.file, this.path);

  void close() => honAvifClose(file);
}

/// Like [decodeAvif], into an [AvifFile]: Flutter copies a buffer made from a file on a worker
/// thread, and one made from bytes on its UI thread. On Windows and Apple platforms the file is
/// made in [dir] (default: the system's temporary folder). Null when no such file can be made.
AvifFile? decodeAvifToFile(Uint8List bytes, {int maxPixels = 0, int threads = 0, String? dir}) {
  final t = threads > 0 ? threads : min(4, Platform.numberOfProcessors);
  return using((arena) {
    final data = arena<Uint8>(bytes.length);
    data.asTypedList(bytes.length).setAll(0, bytes);
    const pathSize = 1024;
    final w = arena<Uint32>(), h = arena<Uint32>(), file = arena<IntPtr>(), path = arena<Uint8>(pathSize).cast<Utf8>();
    final folder = (dir ?? Directory.systemTemp.path).toNativeUtf8(allocator: arena);
    final r = honAvifDecodeFile(data, bytes.length, maxPixels, t, folder, w, h, file, path, pathSize);
    if (r == -1) return null;
    if (r != 0) throw AvifException(honAvifError(r).toDartString());
    return AvifFile._(w.value, h.value, file.value, path.toDartString());
  });
}

/// An empty [AvifFile] for width × height × 4 bytes of another decoder's. Null when no such file can
/// be made here.
AvifFile? emptyPixelFile(int width, int height, {String? dir}) => using((arena) {
      const pathSize = 1024;
      final file = arena<IntPtr>(), path = arena<Uint8>(pathSize).cast<Utf8>();
      if (honAvifFile((dir ?? Directory.systemTemp.path).toNativeUtf8(allocator: arena), file, path, pathSize) != 0) return null;
      return AvifFile._(width, height, file.value, path.toDartString());
    });

/// Pixels another decoder makes, in an [AvifFile]: [write] puts them in the file it's given (a
/// descriptor, or a HANDLE on Windows). Null when no such file can be made here; what [write] throws
/// passes on.
AvifFile? pixelFile(int width, int height, void Function(int file) write, {String? dir}) {
  final made = emptyPixelFile(width, height, dir: dir);
  if (made == null) return null;
  try {
    write(made.file);
  } catch (_) {
    made.close();
    rethrow;
  }
  return made;
}
