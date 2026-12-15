@DefaultAsset('package:hon_html/src/bindings.dart')
library;

import 'dart:ffi';

@Native<Int32 Function(Pointer<Uint8>, Size, Pointer<Pointer<Void>>)>(symbol: 'hon_html_parse')
external int honHtmlParse(Pointer<Uint8> data, int len, Pointer<Pointer<Void>> doc);

@Native<Void Function(Pointer<Void>)>(symbol: 'hon_html_free')
external void honHtmlFree(Pointer<Void> doc);

@Native<Pointer<Void> Function()>(symbol: 'hon_html_selectors_new')
external Pointer<Void> honHtmlSelectorsNew();

@Native<Void Function(Pointer<Void>)>(symbol: 'hon_html_selectors_free')
external void honHtmlSelectorsFree(Pointer<Void> selectors);

@Native<
    Int32 Function(Pointer<Void>, Pointer<Void>, Pointer<Uint8>, Size, Pointer<Uint8>, Size, Size, Pointer<Pointer<Uint8>>,
        Pointer<Size>)>(symbol: 'hon_html_select')
external int honHtmlSelect(Pointer<Void> selectors, Pointer<Void> doc, Pointer<Uint8> selector, int selectorLen,
    Pointer<Uint8> fields, int fieldsLen, int max, Pointer<Pointer<Uint8>> out, Pointer<Size> outLen);

@Native<Void Function(Pointer<Uint8>)>(symbol: 'hon_html_free_buf')
external void honHtmlFreeBuf(Pointer<Uint8> buf);
