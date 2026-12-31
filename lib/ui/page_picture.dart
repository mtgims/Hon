import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

/// A page's picture, or a part of it, filling the box it's given as [fit] says.
class PagePicture extends LeafRenderObjectWidget {
  /// Stays its owner's, who keeps it while this shows it.
  final ui.Image image;
  final BoxFit fit;

  /// Where the picture is in a box of another shape.
  final Alignment alignment;
  const PagePicture(this.image, {super.key, required this.fit, this.alignment = Alignment.center});

  @override
  RenderPagePicture createRenderObject(BuildContext context) => RenderPagePicture(image.clone(), fit, alignment);

  @override
  void updateRenderObject(BuildContext context, RenderPagePicture renderObject) => renderObject
    ..image = image
    ..fit = fit
    ..alignment = alignment;

  @override
  void didUnmountRenderObject(RenderPagePicture renderObject) => renderObject._release();
}

class RenderPagePicture extends RenderBox {
  RenderPagePicture(ui.Image this._image, this._fit, this._alignment);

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
    final whole = Size(image.width.toDouble(), image.height.toDouble());
    final fitted = applyBoxFit(_fit, whole, size);
    context.canvas.drawImageRect(
      image,
      _alignment.inscribe(fitted.source, Offset.zero & whole),
      _alignment.inscribe(fitted.destination, offset & size),
      Paint()..filterQuality = FilterQuality.medium,
    );
  }
}
