import 'dart:typed_data';
import 'dart:ui' as ui;

/// A part of a tall picture: [image] has its rows [from] to [to], and those to draw start at [top].
/// The rest are also in the parts beside it, so its edges are drawn as the middle is.
class ImagePiece {
  const ImagePiece(this.image, {required this.from, required this.to, required this.top});
  final ui.Image image;
  final double from, to, top;
}

/// A picture taller than a graphics chip can hold, in [pieces] from the top down. Passed around and
/// kept as one; only what knows it, [PagePicture], can draw it.
class PiecedImage implements ui.Image {
  PiecedImage(this.width, this.height, this.pieces);

  @override
  final int width, height;
  final List<ImagePiece> pieces;
  bool _gone = false;

  @override
  PiecedImage clone() => PiecedImage(width, height, [for (final p in pieces) ImagePiece(p.image.clone(), from: p.from, to: p.to, top: p.top)]);

  @override
  bool isCloneOf(ui.Image other) => other is PiecedImage && other.pieces.first.image.isCloneOf(pieces.first.image);

  @override
  void dispose() {
    _gone = true;
    for (final p in pieces) {
      p.image.dispose();
    }
  }

  @override
  bool get debugDisposed => _gone;

  @override
  ui.ColorSpace get colorSpace => pieces.first.image.colorSpace;

  @override
  List<StackTrace>? debugGetOpenHandleStackTraces() => pieces.first.image.debugGetOpenHandleStackTraces();

  @override
  Future<ByteData?> toByteData({ui.ImageByteFormat format = ui.ImageByteFormat.rawRgba}) => throw UnsupportedError('A picture in pieces');
}

/// [image] as what a decoder gives.
class PiecedCodec implements ui.Codec, ui.FrameInfo {
  PiecedCodec(this.image);

  @override
  final PiecedImage image;
  @override
  int get frameCount => 1;
  @override
  int get repetitionCount => 0;
  @override
  Duration get duration => Duration.zero;
  @override
  Future<ui.FrameInfo> getNextFrame() async => this;
  @override
  void dispose() {}
}
