import 'dart:typed_data';

typedef PageSize = ({int width, int height});

/// A picture's size as stored, from the start of its file: a few hundred bytes for most, more
/// when a JPEG begins with a camera's or an editor's notes. Null when [start] is too short to
/// say, or isn't a JPEG, PNG, WebP, GIF, AVIF or BMP.
PageSize? imageSize(Uint8List start) {
  final b = ByteData.sublistView(start);
  final size = switch (start) {
    [0xff, 0xd8, ...] => _jpeg(b),
    [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, ...] when start.length >= 24 => (b.getUint32(16), b.getUint32(20)),
    [0x47, 0x49, 0x46, 0x38, ...] when start.length >= 10 => (b.getUint16(6, Endian.little), b.getUint16(8, Endian.little)),
    [0x42, 0x4d, ...] when start.length >= 26 => (b.getInt32(18, Endian.little), b.getInt32(22, Endian.little).abs()),
    _ when _tag(b, 0, 'RIFF') && _tag(b, 8, 'WEBP') => _webp(b),
    _ when _tag(b, 4, 'ftyp') => _avif(b),
    _ => null,
  };
  return size == null || size.$1 <= 0 || size.$2 <= 0 ? null : (width: size.$1, height: size.$2);
}

bool _tag(ByteData b, int at, String tag) {
  if (at + tag.length > b.lengthInBytes) return false;
  for (var i = 0; i < tag.length; i++) {
    if (b.getUint8(at + i) != tag.codeUnitAt(i)) return false;
  }
  return true;
}

(int, int)? _jpeg(ByteData b) {
  var i = 2;
  while (i + 9 <= b.lengthInBytes) {
    if (b.getUint8(i) != 0xff) return null;
    final marker = b.getUint8(i + 1);
    if (marker == 0xff) {
      i++; // padding before a marker
      continue;
    }
    // Every start of frame; C4, C8 and CC are other things in the same range.
    if (marker >= 0xc0 && marker <= 0xcf && marker != 0xc4 && marker != 0xc8 && marker != 0xcc) return (b.getUint16(i + 7), b.getUint16(i + 5));
    i += 2 + b.getUint16(i + 2);
  }
  return null;
}

(int, int)? _webp(ByteData b) {
  if (b.lengthInBytes < 30) return null;
  int u24(int at) => b.getUint16(at, Endian.little) | b.getUint8(at + 2) << 16;
  if (_tag(b, 12, 'VP8X')) return (u24(24) + 1, u24(27) + 1);
  if (_tag(b, 12, 'VP8 ')) return (b.getUint16(26, Endian.little) & 0x3fff, b.getUint16(28, Endian.little) & 0x3fff);
  if (_tag(b, 12, 'VP8L')) {
    final v = b.getUint32(21, Endian.little);
    return ((v & 0x3fff) + 1, (v >> 14 & 0x3fff) + 1);
  }
  return null;
}

/// The largest `ispe` box: a file also lists its preview's and its tiles' sizes there.
(int, int)? _avif(ByteData b) {
  (int, int)? best;
  for (var i = 8; i + 16 <= b.lengthInBytes; i++) {
    if (!_tag(b, i, 'ispe')) continue;
    final (w, h) = (b.getUint32(i + 8), b.getUint32(i + 12));
    if (best == null || w * h > best.$1 * best.$2) best = (w, h);
  }
  return best;
}
