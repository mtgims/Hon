@DefaultAsset('package:avif/src/bindings.dart')
library;

import 'dart:ffi';

import 'package:ffi/ffi.dart';

@Native<Int32 Function(Pointer<Uint8>, Size, Uint32, Int32, Pointer<Uint32>, Pointer<Uint32>, Pointer<Pointer<Uint8>>)>(
    symbol: 'hon_avif_decode')
external int honAvifDecode(Pointer<Uint8> data, int size, int maxPixels, int threads, Pointer<Uint32> width,
    Pointer<Uint32> height, Pointer<Pointer<Uint8>> pixels);

@Native<Void Function(Pointer<Uint8>)>(symbol: 'hon_avif_free')
external void honAvifFree(Pointer<Uint8> pixels);

@Native<Pointer<Utf8> Function(Int32)>(symbol: 'hon_avif_error')
external Pointer<Utf8> honAvifError(int result);

@Native<
    Int32 Function(Pointer<Uint8>, Size, Uint32, Int32, Pointer<Utf8>, Pointer<Uint32>, Pointer<Uint32>, Pointer<IntPtr>,
        Pointer<Utf8>, Size)>(symbol: 'hon_avif_decode_file')
external int honAvifDecodeFile(Pointer<Uint8> data, int size, int maxPixels, int threads, Pointer<Utf8> dir,
    Pointer<Uint32> width, Pointer<Uint32> height, Pointer<IntPtr> file, Pointer<Utf8> path, int pathSize);

@Native<Void Function(IntPtr)>(symbol: 'hon_avif_close')
external void honAvifClose(int file);

@Native<Int32 Function(Pointer<Utf8>, Pointer<IntPtr>, Pointer<Utf8>, Size)>(symbol: 'hon_avif_file')
external int honAvifFile(Pointer<Utf8> dir, Pointer<IntPtr> file, Pointer<Utf8> path, int pathSize);
