import 'dart:typed_data';

import 'package:zxing2/qrcode.dart';

/// The text of a QR code in a picture, or null. [luma] is a byte of brightness per pixel, in rows
/// of [stride] bytes of which the first [width] are the picture.
String? readQr(Uint8List luma, {required int width, required int height, required int stride}) {
  try {
    return QRCodeReader().decode(BinaryBitmap(HybridBinarizer(_Luma(luma, width, height, stride)))).text;
  } catch (_) {
    // Most pictures hold no code, and the reader throws for each, sometimes a RangeError.
    return null;
  }
}

class _Luma extends LuminanceSource {
  _Luma(Uint8List bytes, super.width, super.height, this._stride) : _bytes = bytes.buffer.asInt8List(bytes.offsetInBytes, bytes.length);
  final Int8List _bytes;
  final int _stride;

  @override
  Int8List getRow(int y, Int8List? row) =>
      (row != null && row.length >= width ? row : Int8List(width))..setRange(0, width, _bytes, y * _stride);

  @override
  Int8List getMatrix() {
    if (_stride == width) return _bytes;
    final all = Int8List(width * height);
    for (var y = 0; y < height; y++) {
      all.setRange(y * width, (y + 1) * width, _bytes, y * _stride);
    }
    return all;
  }
}
