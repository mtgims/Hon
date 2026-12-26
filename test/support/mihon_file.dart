import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

// A Mihon backup made by hand from the field numbers in Mihon's backup models. As Kotlin's
// serializer does, a field at its default (0, false, an empty list) is left out.

class Proto {
  final _out = BytesBuilder();
  void _varint(int v) {
    while (v & ~0x7f != 0) {
      _out.addByte((v & 0x7f) | 0x80);
      v >>>= 7;
    }
    _out.addByte(v);
  }

  void integer(int field, int v) {
    if (v == 0) return;
    _varint(field << 3);
    _varint(v);
  }

  void bytes(int field, List<int> b) {
    _varint(field << 3 | 2);
    _varint(b.length);
    _out.add(b);
  }

  void text(int field, String? s) => s == null || s.isEmpty ? null : bytes(field, utf8.encode(s));

  void float(int field, double v) {
    if (v == 0) return;
    _varint(field << 3 | 5);
    _out.add((ByteData(4)..setFloat32(0, v, Endian.little)).buffer.asUint8List());
  }

  Uint8List done() => _out.toBytes();
}

/// [at]: when it was last read, in ms.
typedef MihonCh = ({String url, String name, double number, bool read, int page, int at});

MihonCh mihonCh(double number, {bool read = false, int page = 0, int at = 0, String? url, String? name}) =>
    (url: url ?? '/ch/$number', name: name ?? 'Chapter $number', number: number, read: read, page: page, at: at);

/// [chapters] in reading order; the file has them from the newest, as sites list them.
Uint8List mihonTitle(String title,
    {int source = 7, String? url, List<MihonCh> chapters = const [], List<int> categories = const [], bool favorite = true, int added = 1700000000000, List<String> genres = const [], String author = ''}) {
  final m = Proto()
    ..integer(1, source)
    ..text(2, url ?? '/title/$title')
    ..text(3, title)
    ..text(5, author)
    ..integer(8, 1)
    ..text(9, 'https://img.example/$title.jpg');
  for (final g in genres) {
    m.text(7, g);
  }
  m.integer(13, added);
  for (final (i, c) in chapters.reversed.indexed) {
    m.bytes(16, (Proto()
          ..text(1, c.url)
          ..text(2, c.name)
          ..text(3, 'Some Scans')
          ..integer(4, c.read ? 1 : 0)
          ..integer(6, c.page)
          ..integer(8, 1600000000000)
          ..float(9, c.number)
          ..integer(10, i))
        .done());
  }
  for (final c in categories) {
    // Never left out: it's in a list.
    m._varint(17 << 3);
    m._varint(c);
  }
  if (!favorite) {
    m._varint(100 << 3);
    m._varint(0);
  }
  for (final c in chapters) {
    if (c.at > 0) m.bytes(104, (Proto()..text(1, c.url)..integer(2, c.at)).done());
  }
  return m.done();
}

Uint8List mihonFile(List<Uint8List> titles, {List<String> categories = const [], Map<int, String> sources = const {7: 'Seven Scans'}, bool zipped = true}) {
  final b = Proto();
  for (final t in titles) {
    b.bytes(1, t);
  }
  for (final (i, c) in categories.indexed) {
    b.bytes(2, (Proto()..text(1, c)..integer(2, i)..integer(3, i + 1)).done());
  }
  for (final MapEntry(:key, :value) in sources.entries) {
    b.bytes(101, (Proto()..text(1, value)..integer(2, key)..text(3, 'en')).done());
  }
  // Settings, which can hold sign-ins.
  b.bytes(104, (Proto()..text(1, 'token')..text(2, 'secret')).done());
  final raw = b.done();
  return zipped ? Uint8List.fromList(gzip.encode(raw)) : raw;
}
