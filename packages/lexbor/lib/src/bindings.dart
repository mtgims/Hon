@DefaultAsset('package:lexbor/src/bindings.dart')
library;

import 'dart:ffi';

@Native<Pointer<Void> Function(Pointer<Uint8>, Size)>(symbol: 'hon_html_parse')
external Pointer<Void> honHtmlParse(Pointer<Uint8> data, int len);

@Native<Void Function(Pointer<Void>)>(symbol: 'hon_html_free')
external void honHtmlFree(Pointer<Void> doc);

@Native<Int32 Function(Pointer<Void>, Pointer<Uint8>, Size, Pointer<Pointer<Uint8>>, Pointer<Size>)>(symbol: 'hon_html_select')
external int honHtmlSelect(Pointer<Void> doc, Pointer<Uint8> sel, int len, Pointer<Pointer<Uint8>> out, Pointer<Size> outLen);

@Native<Void Function(Pointer<Uint8>)>(symbol: 'hon_html_free_buf')
external void honHtmlFreeBuf(Pointer<Uint8> buf);
