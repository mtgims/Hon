/// Pages as some sites hide them, made whole: encrypted files opened, and WebP pictures whose
/// pieces were shuffled decoded with each piece in its place. All of it blocks: call it off the UI
/// isolate.
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'src/bindings.dart';

/// Built where Hon runs; not on Fuchsia or the web.
bool get pageCodecBuilt => Platform.isLinux || Platform.isWindows || Platform.isAndroid || Platform.isIOS || Platform.isMacOS;

class PageCodecException implements Exception {
  final String message;
  const PageCodecException(this.message);
  @override
  String toString() => message;
}

void _check(int result) {
  if (result == 0) return;
  throw PageCodecException(switch (result) {
    1 => 'The page did not open with its key',
    2 => 'The page is not a picture that can be read here',
    3 => 'A piece is outside the page',
    4 => 'The page is too big',
    6 => 'The page has colors or a turn of its own',
    _ => 'The page could not be put together',
  });
}

Pointer<Uint8> _copied(Uint8List b, Allocator to) => to<Uint8>(b.isEmpty ? 1 : b.length)..asTypedList(b.length).setAll(0, b);

/// [sealed] in RFC 8188's `aes128gcm`, opened with [key].
Uint8List unseal(Uint8List sealed, Uint8List key) => using((arena) {
      final out = arena<Uint8>(sealed.isEmpty ? 1 : sealed.length), length = arena<Size>();
      _check(honPageUnseal(_copied(sealed, arena), sealed.length, _copied(key, arena), key.length, out, length));
      return Uint8List.fromList(out.asTypedList(length.value));
    }, malloc);

/// Where the pieces of a picture go on a page of [width]×[height]. [pieces] has seven numbers for
/// each: source x and y, width, height, then its place's x and y, and how it's mirrored: 0 not,
/// 1 left to right, 2 top to bottom, 3 both.
class Arrangement {
  final int width, height;
  final Int32List pieces;
  const Arrangement(this.width, this.height, this.pieces);
}

bool isWebp(Uint8List b) => b.length >= 12 && _tag(b, 0, 'RIFF') && _tag(b, 8, 'WEBP');

bool _tag(Uint8List b, int at, String tag) {
  for (var i = 0; i < 4; i++) {
    if (b[at + i] != tag.codeUnitAt(i)) return false;
  }
  return true;
}

// A chunk of its own at the end of the file, which other readers of a WebP skip.
const _chunk = 'HONP';
const _maxPixels = 1 << 27;

/// [webp] with [a] inside it, for [arrangementOf] to find; still a WebP file.
Uint8List arranged(Uint8List webp, Arrangement a) {
  final size = 8 + a.pieces.length * 4;
  final start = webp.length + (webp.length & 1);
  final out = Uint8List(start + 8 + size)..setAll(0, webp);
  final b = ByteData.sublistView(out);
  for (var i = 0; i < 4; i++) {
    out[start + i] = _chunk.codeUnitAt(i);
  }
  b
    ..setUint32(4, out.length - 8, Endian.little)
    ..setUint32(start + 4, size, Endian.little)
    ..setUint32(start + 8, a.width, Endian.little)
    ..setUint32(start + 12, a.height, Endian.little);
  for (var i = 0; i < a.pieces.length; i++) {
    b.setInt32(start + 16 + i * 4, a.pieces[i], Endian.little);
  }
  return out;
}

/// The arrangement [arranged] put in [file]; null for any other file.
Arrangement? arrangementOf(Uint8List file) {
  if (!isWebp(file)) return null;
  final b = ByteData.sublistView(file);
  for (var at = 12; at + 8 <= file.length;) {
    final size = b.getUint32(at + 4, Endian.little);
    if (_tag(file, at, _chunk)) {
      if (size < 8 || (size - 8) % 28 != 0 || at + 8 + size > file.length) return null;
      final width = b.getUint32(at + 8, Endian.little), height = b.getUint32(at + 12, Endian.little);
      if (width == 0 || height == 0 || width > _maxPixels || height > _maxPixels ~/ width) return null;
      return Arrangement(width, height,
          Int32List.fromList([for (var i = at + 16; i < at + 8 + size; i += 4) b.getInt32(i, Endian.little)]));
    }
    at += 8 + size + (size & 1);
  }
  return null;
}

/// The page [file] holds, as premultiplied RGBA at [out], which has room for [length] bytes:
/// the arrangement's width × height × 4.
void decodeArranged(Uint8List file, Arrangement a, Pointer<Uint8> out, int length) => using((arena) {
      _check(honPageDecode(_copied(file, arena), file.length, _numbers(a, arena), a.pieces.length, a.width, a.height, out, length));
    }, malloc);

/// The same pixels written to [to], an open file that stays the caller's: its descriptor, or its
/// HANDLE on Windows.
void decodeArrangedToFile(Uint8List file, Arrangement a, int to) => using((arena) {
      _check(honPageDecodeFile(_copied(file, arena), file.length, _numbers(a, arena), a.pieces.length, a.width, a.height, to));
    }, malloc);

/// The width and height a JPEG, PNG or WebP says it has, from its first bytes; null for anything else.
(int, int)? pictureSize(Uint8List b) {
  final d = ByteData.sublistView(b);
  if (isPng(b)) return (d.getUint32(16), d.getUint32(20));
  if (b.length >= 30 && isWebp(b)) {
    int u24(int at) => d.getUint16(at, Endian.little) | b[at + 2] << 16;
    if (_tag(b, 12, 'VP8X')) return (u24(24) + 1, u24(27) + 1);
    if (_tag(b, 12, 'VP8 ')) return (d.getUint16(26, Endian.little) & 0x3fff, d.getUint16(28, Endian.little) & 0x3fff);
    if (!_tag(b, 12, 'VP8L')) return null;
    final bits = d.getUint32(21, Endian.little);
    return ((bits & 0x3fff) + 1, (bits >> 14 & 0x3fff) + 1);
  }
  if (b.length < 4 || d.getUint16(0) != 0xffd8) return null;
  for (var at = 2; at + 9 <= b.length;) {
    if (b[at] != 0xff) return null;
    final marker = b[at + 1];
    if (marker == 0xff) {
      at++;
      continue;
    }
    // The frame's header; C4, C8 and CC are other things.
    if (marker >= 0xc0 && marker <= 0xcf && marker != 0xc4 && marker != 0xc8 && marker != 0xcc) return (d.getUint16(at + 7), d.getUint16(at + 5));
    if (marker == 0xda || marker == 0xd9) return null;
    at += 2 + d.getUint16(at + 2);
  }
  return null;
}

/// The page [file] holds, [width]×[height], as premultiplied RGBA in open files (descriptors, or
/// HANDLEs on Windows): each one's [rows] begin and end where its pair says. With [raw], [file] is
/// those pixels already.
void splitPage(Uint8List file, int width, int height, List<int> files, List<(int, int)> rows, {bool raw = false}) => using((arena) {
      final to = arena<IntPtr>(files.length), ranges = arena<Uint32>(files.length * 2);
      for (var i = 0; i < files.length; i++) {
        to[i] = files[i];
        ranges[i * 2] = rows[i].$1;
        ranges[i * 2 + 1] = rows[i].$2;
      }
      _check(honPageSplit(_copied(file, arena), file.length, raw ? 1 : 0, width, height, to, ranges, files.length));
    }, malloc);

bool isPng(Uint8List b) => b.length >= 24 && ByteData.sublistView(b).getUint32(0) == 0x89504e47;

/// The PNG [file], [width]×[height], averaged down to [toWidth]×[toHeight] as its rows are read, so
/// it's never whole in memory. Premultiplied RGBA.
Uint8List shrinkPng(Uint8List file, int width, int height, int toWidth, int toHeight) => using((arena) {
      final length = toWidth * toHeight * 4, out = arena<Uint8>(length);
      _check(honPageSmall(_copied(file, arena), file.length, width, height, toWidth, toHeight, out, length));
      return Uint8List.fromList(out.asTypedList(length));
    }, malloc);

/// The page [file] holds as a WebP file that's whole for every reader.
Uint8List saveArranged(Uint8List file, Arrangement a, {double quality = 95}) => using((arena) {
      final saved = arena<Pointer<Uint8>>(), length = arena<Size>();
      _check(honPageSave(_copied(file, arena), file.length, _numbers(a, arena), a.pieces.length, a.width, a.height, quality, saved, length));
      try {
        return Uint8List.fromList(saved.value.asTypedList(length.value));
      } finally {
        honPageFree(saved.value, length.value);
      }
    }, malloc);

Pointer<Int32> _numbers(Arrangement a, Allocator to) =>
    to<Int32>(a.pieces.isEmpty ? 1 : a.pieces.length)..asTypedList(a.pieces.length).setAll(0, a.pieces);
