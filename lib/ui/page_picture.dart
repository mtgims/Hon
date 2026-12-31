import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

/// A page's picture, or a part of it, filling the box it's given as [fit] says.
class PagePicture extends LeafRenderObjectWidget {
  /// Stays its owner's, who keeps it while this shows it.
  final ui.Image image;
  final BoxFit fit;

  /// Where the picture is in a box of another shape.
  final Alignment alignment;

  /// The part of the picture that is drawn, in shares of its size.
  final Rect part;
  final ColorFilter? colors;
  static const whole = Rect.fromLTRB(0, 0, 1, 1);
  const PagePicture(this.image, {super.key, required this.fit, this.alignment = Alignment.center, this.part = whole, this.colors});

  @override
  RenderPagePicture createRenderObject(BuildContext context) => RenderPagePicture(image.clone(), fit, alignment, part, colors);

  @override
  void updateRenderObject(BuildContext context, RenderPagePicture renderObject) => renderObject
    ..image = image
    ..fit = fit
    ..alignment = alignment
    ..part = part
    ..colors = colors;

  @override
  void didUnmountRenderObject(RenderPagePicture renderObject) => renderObject._release();
}

class RenderPagePicture extends RenderBox {
  RenderPagePicture(ui.Image this._image, this._fit, this._alignment, this._part, this._colors);

  ui.Image? _image;
  set image(ui.Image v) {
    if (_image case final had? when had.isCloneOf(v)) return;
    _image?.dispose();
    _image = v.clone();
    markNeedsPaint();
  }

  BoxFit _fit;
  set fit(BoxFit v) {
    if (v == _fit) return;
    _fit = v;
    markNeedsPaint();
  }

  Alignment _alignment;
  set alignment(Alignment v) {
    if (v == _alignment) return;
    _alignment = v;
    markNeedsPaint();
  }

  Rect _part;
  set part(Rect v) {
    if (v == _part) return;
    _part = v;
    markNeedsPaint();
  }

  ColorFilter? _colors;
  set colors(ColorFilter? v) {
    if (v == _colors) return;
    _colors = v;
    markNeedsPaint();
  }

  void _release() {
    _image?.dispose();
    _image = null;
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  bool hitTestSelf(Offset position) => true;

  @override
  void paint(PaintingContext context, Offset offset) {
    final image = _image;
    if (image == null || size.isEmpty) return;
    final w = image.width, h = image.height, from = Rect.fromLTRB(_part.left * w, _part.top * h, _part.right * w, _part.bottom * h);
    final fitted = applyBoxFit(_fit, from.size, size);
    context.canvas.drawImageRect(
      image,
      _alignment.inscribe(fitted.source, from),
      _alignment.inscribe(fitted.destination, offset & size),
      Paint()
        ..filterQuality = FilterQuality.medium
        ..colorFilter = _colors,
    );
  }
}
