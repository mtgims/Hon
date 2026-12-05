import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Just enough zip for extension packages: stored and deflated entries, no encryption,
/// spanning or zip64. Reading checks sizes and CRCs, and stops inflating at the size the
/// entry declared, so a small file can't unpack into gigabytes.
Map<String, Uint8List> readZip(Uint8List bytes, {int maxEntries = 2000, int maxTotal = 32 << 20}) {
  final d = ByteData.sublistView(bytes);
  // The end record is in the last 22 bytes plus a comment of up to 64 KB.
  var end = -1;
  for (var i = bytes.length - 22; i >= 0 && i >= bytes.length - 22 - 0xffff; i--) {
    if (d.getUint32(i, Endian.little) == 0x06054b50) {
      end = i;
      break;
    }
  }
  if (end < 0) throw const FormatException('Not a zip file');
  final count = d.getUint16(end + 10, Endian.little);
  var at = d.getUint32(end + 16, Endian.little);
  if (count > maxEntries) throw FormatException('More than $maxEntries files');
  final out = <String, Uint8List>{};
  var total = 0;
  for (var n = 0; n < count; n++) {
    if (at + 46 > bytes.length || d.getUint32(at, Endian.little) != 0x02014b50) throw const FormatException('Broken zip directory');
    final flags = d.getUint16(at + 8, Endian.little);
    final method = d.getUint16(at + 10, Endian.little);
    final crc = d.getUint32(at + 16, Endian.little);
    final packed = d.getUint32(at + 20, Endian.little);
    final size = d.getUint32(at + 24, Endian.little);
    final nameLen = d.getUint16(at + 28, Endian.little);
    final extraLen = d.getUint16(at + 30, Endian.little);
    final commentLen = d.getUint16(at + 32, Endian.little);
    final local = d.getUint32(at + 42, Endian.little);
    if (at + 46 + nameLen > bytes.length) throw const FormatException('Broken zip directory');
    final name = utf8.decode(bytes.sublist(at + 46, at + 46 + nameLen), allowMalformed: true);
    at += 46 + nameLen + extraLen + commentLen;
    if (name.endsWith('/')) continue;
    if (flags & 1 != 0) throw FormatException('$name is encrypted');
    if (packed == 0xffffffff || size == 0xffffffff) throw FormatException('$name is too large');
    total += size;
    if (total > maxTotal) throw FormatException('It unpacks to more than ${maxTotal >> 20} MB');
    if (local + 30 > bytes.length || d.getUint32(local, Endian.little) != 0x04034b50) throw FormatException('Broken entry $name');
    final start = local + 30 + d.getUint16(local + 26, Endian.little) + d.getUint16(local + 28, Endian.little);
    if (start + packed > bytes.length) throw FormatException('$name is cut short');
    final raw = Uint8List.sublistView(bytes, start, start + packed);
    final Uint8List data;
    switch (method) {
      case 0:
        data = Uint8List.fromList(raw);
      case 8:
        data = _inflate(raw, size, name);
      default:
        throw FormatException('$name uses a compression other than deflate');
    }
    if (data.length != size || _crc32(data) != crc) throw FormatException('$name is damaged');
    if (out.containsKey(name)) throw FormatException('$name is in it twice');
    out[name] = data;
  }
  return out;
}

Uint8List _inflate(Uint8List raw, int size, String name) {
  final out = BytesBuilder(copy: false);
  final inflater = ZLibDecoder(raw: true).startChunkedConversion(_Capped(out, size));
  // Small chunks keep what one step can produce small too.
  try {
    for (var i = 0; i < raw.length; i += 4096) {
      inflater.add(Uint8List.sublistView(raw, i, i + 4096 > raw.length ? raw.length : i + 4096));
    }
    inflater.close();
  } on _TooLarge {
    throw FormatException('$name is larger than it says');
  } on Exception {
    // zlib's own "Filter error, bad data".
    throw FormatException('$name is damaged');
  }
  return out.takeBytes();
}

class _TooLarge implements Exception {}

class _Capped implements Sink<List<int>> {
  final BytesBuilder out;
  final int max;
  _Capped(this.out, this.max);

  @override
  void add(List<int> chunk) {
    if (out.length + chunk.length > max) throw _TooLarge();
    out.add(chunk);
  }

  @override
  void close() {}
}

/// A zip of [files], deflated, in the order given, with a fixed timestamp so the same files
/// always give the same bytes (and the same sha256 in a repo).
Uint8List writeZip(Map<String, Uint8List> files) {
  final body = BytesBuilder(copy: false), dir = BytesBuilder(copy: false);
  var count = 0;
  for (final MapEntry(key: name, value: data) in files.entries) {
    final nameBytes = utf8.encode(name);
    final deflated = Uint8List.fromList(ZLibEncoder(raw: true, level: 9).convert(data));
    final store = deflated.length >= data.length;
    final packed = store ? data : deflated;
    final crc = _crc32(data);
    // 1980-01-01 00:00, the earliest a zip can say.
    const time = 0, date = 0x21;
    Uint8List header(int sig, int size) {
      final h = ByteData(size);
      h.setUint32(0, sig, Endian.little);
      return h.buffer.asUint8List();
    }

    final offset = body.length;
    final l = header(0x04034b50, 30);
    ByteData.sublistView(l)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(6, 0x800, Endian.little) // names are UTF-8
      ..setUint16(8, store ? 0 : 8, Endian.little)
      ..setUint16(10, time, Endian.little)
      ..setUint16(12, date, Endian.little)
      ..setUint32(14, crc, Endian.little)
      ..setUint32(18, packed.length, Endian.little)
      ..setUint32(22, data.length, Endian.little)
      ..setUint16(26, nameBytes.length, Endian.little);
    body
      ..add(l)
      ..add(nameBytes)
      ..add(packed);

    final c = header(0x02014b50, 46);
    ByteData.sublistView(c)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(6, 20, Endian.little)
      ..setUint16(8, 0x800, Endian.little)
      ..setUint16(10, store ? 0 : 8, Endian.little)
      ..setUint16(12, time, Endian.little)
      ..setUint16(14, date, Endian.little)
      ..setUint32(16, crc, Endian.little)
      ..setUint32(20, packed.length, Endian.little)
      ..setUint32(24, data.length, Endian.little)
      ..setUint16(28, nameBytes.length, Endian.little)
      ..setUint32(42, offset, Endian.little);
    dir
      ..add(c)
      ..add(nameBytes);
    count++;
  }
  final dirStart = body.length, dirBytes = dir.takeBytes();
  final e = ByteData(22)
    ..setUint32(0, 0x06054b50, Endian.little)
    ..setUint16(8, count, Endian.little)
    ..setUint16(10, count, Endian.little)
    ..setUint32(12, dirBytes.length, Endian.little)
    ..setUint32(16, dirStart, Endian.little);
  body
    ..add(dirBytes)
    ..add(e.buffer.asUint8List());
  return body.takeBytes();
}

final _crcTable = Uint32List.fromList([
  for (var n = 0; n < 256; n++)
    () {
      var c = n;
      for (var k = 0; k < 8; k++) {
        c = c & 1 != 0 ? 0xedb88320 ^ (c >> 1) : c >> 1;
      }
      return c;
    }(),
]);

int _crc32(Uint8List data) {
  var c = 0xffffffff;
  for (final b in data) {
    c = _crcTable[(c ^ b) & 0xff] ^ (c >> 8);
  }
  return c ^ 0xffffffff;
}
