import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'src/bindings.dart';

class BadSelector implements Exception {}

class LexborPage {
  final Pointer<Void> _doc;
  LexborPage._(this._doc);

  factory LexborPage.parse(Uint8List bytes) {
    final p = malloc<Uint8>(bytes.length);
    p.asTypedList(bytes.length).setAll(0, bytes);
    final doc = honHtmlParse(p, bytes.length);
    malloc.free(p);
    if (doc == nullptr) throw StateError('parse failed');
    return LexborPage._(doc);
  }

  /// The JSON text of [{text, html, attrs}].
  String selectJson(String selector) {
    final s = utf8.encode(selector);
    final sp = malloc<Uint8>(s.isEmpty ? 1 : s.length)..asTypedList(s.length).setAll(0, s);
    final out = malloc<Pointer<Uint8>>(), len = malloc<Size>();
    try {
      final rc = honHtmlSelect(_doc, sp, s.length, out, len);
      if (rc == 1) throw BadSelector();
      if (rc != 0) throw StateError('select failed: $rc');
      final r = utf8.decode(out.value.asTypedList(len.value), allowMalformed: true);
      honHtmlFreeBuf(out.value);
      return r;
    } finally {
      malloc.free(sp);
      malloc.free(out);
      malloc.free(len);
    }
  }

  void dispose() => honHtmlFree(_doc);
}
