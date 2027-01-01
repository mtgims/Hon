@DefaultAsset('package:page_codec/src/bindings.dart')
library;

import 'dart:ffi';

@Native<Int32 Function(Pointer<Uint8>, Size, Pointer<Uint8>, Size, Pointer<Uint8>, Pointer<Size>)>(symbol: 'hon_page_unseal')
external int honPageUnseal(Pointer<Uint8> data, int len, Pointer<Uint8> key, int keyLen, Pointer<Uint8> out, Pointer<Size> outLen);

@Native<Int32 Function(Pointer<Uint8>, Size, Pointer<Int32>, Size, Uint32, Uint32, Pointer<Uint8>, Size)>(symbol: 'hon_page_decode')
external int honPageDecode(
    Pointer<Uint8> data, int len, Pointer<Int32> pieces, int piecesLen, int width, int height, Pointer<Uint8> out, int outLen);

@Native<Int32 Function(Pointer<Uint8>, Size, Pointer<Int32>, Size, Uint32, Uint32, IntPtr)>(symbol: 'hon_page_decode_file')
external int honPageDecodeFile(Pointer<Uint8> data, int len, Pointer<Int32> pieces, int piecesLen, int width, int height, int file);

@Native<
    Int32 Function(Pointer<Uint8>, Size, Pointer<Int32>, Size, Uint32, Uint32, Float, Pointer<Pointer<Uint8>>,
        Pointer<Size>)>(symbol: 'hon_page_save')
external int honPageSave(Pointer<Uint8> data, int len, Pointer<Int32> pieces, int piecesLen, int width, int height, double quality,
    Pointer<Pointer<Uint8>> file, Pointer<Size> fileLen);

@Native<Int32 Function(Pointer<Uint8>, Size, Int32, Uint32, Uint32, Pointer<IntPtr>, Pointer<Uint32>, Size)>(symbol: 'hon_page_split')
external int honPageSplit(Pointer<Uint8> data, int len, int raw, int width, int height, Pointer<IntPtr> files, Pointer<Uint32> rows, int count);

@Native<Int32 Function(Pointer<Uint8>, Size, Uint32, Uint32, Uint32, Uint32, Pointer<Uint8>, Size)>(symbol: 'hon_page_small')
external int honPageSmall(Pointer<Uint8> data, int len, int width, int height, int toWidth, int toHeight, Pointer<Uint8> out, int outLen);

@Native<Void Function(Pointer<Uint8>, Size)>(symbol: 'hon_page_free')
external void honPageFree(Pointer<Uint8> file, int len);
