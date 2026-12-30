import 'dart:io';
import 'dart:typed_data';

/// [file] unpacked, or null when it's damaged, cut short, or unpacks to more than [max] bytes.
Uint8List? gunzip(Uint8List file, int max) {
  final out = BytesBuilder(copy: false);
  final into = gzip.decoder.startChunkedConversion(_Capped(out, max));
  try {
    const step = 1 << 16;
    for (var i = 0; i < file.length; i += step) {
      into.add(Uint8List.sublistView(file, i, i + step > file.length ? file.length : i + step));
    }
    into.close();
  } on FormatException {
    return null;
  }
  // The decoder says nothing of a file that ends early; gzip's last four bytes are its length.
  if (file.length < 18 || ByteData.sublistView(file).getUint32(file.length - 4, Endian.little) != out.length & 0xffffffff) return null;
  return out.takeBytes();
}

class _Capped implements Sink<List<int>> {
  final BytesBuilder out;
  final int max;
  _Capped(this.out, this.max);
  @override
  void add(List<int> data) {
    if (out.length + data.length > max) throw const FormatException('Too large');
    out.add(data);
  }

  @override
  void close() {}
}
