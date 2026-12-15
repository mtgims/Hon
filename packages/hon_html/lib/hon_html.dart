import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'src/bindings.dart';

class BadSelector implements Exception {
  final String selector;
  BadSelector(this.selector);

  @override
  String toString() => 'Bad selector "$selector"';
}

/// The answer would pass the size it was given.
class SelectTooBig implements Exception {}

/// The page would take far more nodes or time to parse than any real page does.
class PageTooComplex implements Exception {}

/// The selector took too long on this page.
class SelectTooSlow implements Exception {}

/// A page parsed for selecting. Its memory is native: [dispose] it when done.
final class HtmlDoc implements Finalizable {
  static final _finalizer = NativeFinalizer(Native.addressOf<NativeFunction<Void Function(Pointer<Void>)>>(honHtmlFree));
  Pointer<Void> _doc;

  HtmlDoc._(this._doc) {
    _finalizer.attach(this, _doc, detach: this);
  }

  /// [utf8] is the page as UTF-8; bytes that aren't come out as U+FFFD. Throws
  /// [PageTooComplex].
  factory HtmlDoc.parse(List<int> utf8) {
    final p = malloc<Uint8>(utf8.isEmpty ? 1 : utf8.length);
    final out = malloc<Pointer<Void>>();
    try {
      p.asTypedList(utf8.length).setAll(0, utf8);
      return switch (honHtmlParse(p, utf8.length, out)) {
        0 => HtmlDoc._(out.value),
        5 => throw PageTooComplex(),
        _ => throw StateError('Not enough memory to parse the page'),
      };
    } finally {
      malloc.free(p);
      malloc.free(out);
    }
  }

  bool get disposed => _doc == nullptr;

  void dispose() {
    if (_doc == nullptr) return;
    _finalizer.detach(this);
    honHtmlFree(_doc);
    _doc = nullptr;
  }
}

/// What a select reads for each match: the first element [selector] finds in it (an empty one:
/// the match itself), or with [all] every one, and of that its trimmed text or [attr].
class HtmlField {
  final String name, selector;
  final String? attr;
  final bool all;
  const HtmlField(this.name, this.selector, {this.attr, this.all = false});
}

/// A select's answer: JSON text in native memory, followed by a 0 byte. [dispose] it when done.
final class HtmlJson implements Finalizable {
  static final _finalizer = NativeFinalizer(Native.addressOf<NativeFunction<Void Function(Pointer<Uint8>)>>(honHtmlFreeBuf).cast());
  Pointer<Uint8> _data;
  final int length;

  HtmlJson._(this._data, this.length) {
    _finalizer.attach(this, _data.cast(), detach: this);
  }

  Pointer<Uint8> get data => _data;

  String get text => utf8.decode(_data.asTypedList(length));

  void dispose() {
    if (_data == nullptr) return;
    _finalizer.detach(this);
    honHtmlFreeBuf(_data);
    _data = nullptr;
  }
}

/// Compiles selectors and keeps the last ones used. One per isolate at a time.
final class HtmlSelectors implements Finalizable {
  static final _finalizer = NativeFinalizer(Native.addressOf<NativeFunction<Void Function(Pointer<Void>)>>(honHtmlSelectorsFree));
  Pointer<Void> _s;

  HtmlSelectors() : _s = honHtmlSelectorsNew() {
    if (_s == nullptr) throw StateError('Not enough memory for selectors');
    _finalizer.attach(this, _s, detach: this);
  }

  /// Without [fields], each match as `{text, html, attrs}`; with them, an object of just those
  /// per match. Throws [BadSelector], [SelectTooBig] past [max] bytes of JSON, or [SelectTooSlow].
  HtmlJson select(HtmlDoc doc, String selector, {List<HtmlField>? fields, required int max}) {
    if (_s == nullptr || doc.disposed) throw StateError('Used after dispose');
    final sel = utf8.encode(selector);
    final packed = fields == null ? null : _pack(fields);
    final sp = malloc<Uint8>(sel.isEmpty ? 1 : sel.length);
    final fp = packed == null ? nullptr : malloc<Uint8>(packed.length);
    final out = malloc<Pointer<Uint8>>(), len = malloc<Size>();
    try {
      sp.asTypedList(sel.length).setAll(0, sel);
      if (packed != null) fp.asTypedList(packed.length).setAll(0, packed);
      final rc = honHtmlSelect(_s, doc._doc, sp, sel.length, fp, packed?.length ?? 0, max, out, len);
      switch (rc) {
        case 0:
          return HtmlJson._(out.value, len.value);
        case 1:
          throw BadSelector(len.value == 0 ? selector : fields![len.value - 1].selector);
        case 3:
          throw SelectTooBig();
        case 4:
          throw ArgumentError('fields');
        case 5:
          throw SelectTooSlow();
        default:
          throw StateError('Not enough memory to select');
      }
    } finally {
      malloc.free(sp);
      if (fp != nullptr) malloc.free(fp);
      malloc.free(out);
      malloc.free(len);
    }
  }

  static Uint8List _pack(List<HtmlField> fields) {
    final b = BytesBuilder(copy: false);
    void u32(int v) => b.add((ByteData(4)..setUint32(0, v, Endian.little)).buffer.asUint8List());
    void str(String s) {
      final e = utf8.encode(s);
      u32(e.length);
      b.add(e);
    }

    u32(fields.length);
    for (final f in fields) {
      str(f.name);
      b.addByte((f.all ? 1 : 0) | (f.attr != null ? 2 : 0));
      str(f.selector);
      if (f.attr != null) str(f.attr!);
    }
    return b.takeBytes();
  }

  void dispose() {
    if (_s == nullptr) return;
    _finalizer.detach(this);
    honHtmlSelectorsFree(_s);
    _s = nullptr;
  }
}
