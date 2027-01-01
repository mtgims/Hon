import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import '../core/pieced_image.dart';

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
    final src = _alignment.inscribe(fitted.source, from), to = _alignment.inscribe(fitted.destination, offset & size);
    final paint = Paint()
      ..filterQuality = FilterQuality.medium
      ..colorFilter = _colors;
    if (image is! PiecedImage) return context.canvas.drawImageRect(image, src, to, paint);
    final pieces = image.pieces, k = to.height / src.height;
    for (final (i, p) in pieces.indexed) {
      // A pixel of the screen or more goes under the next one, or what's behind the page shows between them.
      final end = i + 1 < pieces.length ? math.min(p.to, pieces[i + 1].top + math.max(2, 2 / k)) : p.to;
      final a = math.max(src.top, p.top), b = math.min(src.bottom, end);
      if (a >= b) continue;
      final sx = p.image.width / w, sy = p.image.height / (p.to - p.from);
      context.canvas.drawImageRect(
        p.image,
        Rect.fromLTRB(src.left * sx, (a - p.from) * sy, src.right * sx, (b - p.from) * sy),
        Rect.fromLTRB(to.left, to.top + (a - src.top) * k, to.right, to.top + (b - src.top) * k),
        paint,
      );
    }
  }
}
