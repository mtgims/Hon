part of 'kit.dart';

/// How [text] in [style] is laid out where [context] would draw it: the style resolved as [Text]
/// resolves it (the inherited style, the system's bold text), with the screen's text scale,
/// direction and locale, or the [textScaler] the [Text] is given. Text measured any other way can
/// come out narrower than it's drawn.
({double width, double height, bool cut}) measureText(BuildContext context, String text, TextStyle? style,
    {int? maxLines, double maxWidth = double.infinity, TextScaler? textScaler}) {
  final inherited = DefaultTextStyle.of(context);
  var resolved = style == null || style.inherit ? inherited.style.merge(style) : style;
  if (MediaQuery.boldTextOf(context)) resolved = resolved.merge(const TextStyle(fontWeight: FontWeight.bold));
  final painter = TextPainter(
    text: TextSpan(text: text, style: resolved),
    textDirection: Directionality.maybeOf(context) ?? TextDirection.ltr,
    locale: Localizations.maybeLocaleOf(context),
    textScaler: textScaler ?? MediaQuery.textScalerOf(context),
    textWidthBasis: inherited.textWidthBasis,
    textHeightBehavior: inherited.textHeightBehavior ?? DefaultTextHeightBehavior.maybeOf(context),
    maxLines: maxLines,
  )..layout(maxWidth: maxWidth);
  final size = (width: painter.width, height: painter.height, cut: painter.didExceedMaxLines);
  painter.dispose();
  return size;
}

/// [base] (the screen's scaler unless given) made as much smaller as [text]'s longest word needs to
/// fit in [width]; [base] itself when every word fits.
TextScaler wordsFit(BuildContext context, String text, TextStyle? style, double width, {TextScaler? base}) {
  base ??= MediaQuery.textScalerOf(context);
  final widest = widestWord(context, text, style, textScaler: base);
  return widest <= width || width <= 0 ? base : _Shrunk(base, width / widest);
}

/// The width of [text]'s longest word, the narrowest it can be laid out without breaking one.
double widestWord(BuildContext context, String text, TextStyle? style, {TextScaler? textScaler}) =>
    text.trim().split(RegExp(r'\s+')).fold(0.0, (w, word) => math.max(w, measureText(context, word, style, textScaler: textScaler).width));

class _Shrunk extends TextScaler {
  const _Shrunk(this.base, this.by);
  final TextScaler base;
  final double by;

  @override
  double scale(double fontSize) => base.scale(fontSize) * by;

  @override
  // ignore: deprecated_member_use (TextScaler still declares it, and old callers read it)
  double get textScaleFactor => base.textScaleFactor * by;

  @override
  bool operator ==(Object other) => other is _Shrunk && other.base == base && other.by == by;

  @override
  int get hashCode => Object.hash(base, by);
}

/// A label in one of a row's equal slots (a strip of buttons, a menu's tiles): drawn smaller when a
/// word of it wouldn't fit the slot, so no word breaks.
class SlotLabel extends StatelessWidget {
  const SlotLabel(this.text, {super.key, this.style, this.maxLines = 2, this.textAlign = TextAlign.center});
  final String text;
  final TextStyle? style;
  final int maxLines;
  final TextAlign textAlign;

  @override
  Widget build(BuildContext context) => _Shrink(
      need: widestWord(context, text, style),
      child: Text(text, style: style, maxLines: maxLines, textAlign: textAlign, overflow: TextOverflow.ellipsis));
}

/// Lays [child] out at least [need] wide, and draws it scaled down to the width it's given.
class _Shrink extends SingleChildRenderObjectWidget {
  const _Shrink({required this.need, required super.child});
  final double need;

  @override
  _RenderShrink createRenderObject(BuildContext context) => _RenderShrink(need);

  @override
  void updateRenderObject(BuildContext context, _RenderShrink renderObject) => renderObject.need = need;
}

class _RenderShrink extends RenderProxyBox {
  _RenderShrink(this._need);

  double _need;
  set need(double n) {
    if (n == _need) return;
    _need = n;
    markNeedsLayout();
  }

  double _scale = 1;

  double _scaleFor(double width) => width.isFinite && width < _need && width > 0 ? width / _need : 1;

  BoxConstraints _inner(BoxConstraints c, double s) =>
      s == 1 ? c : BoxConstraints(minWidth: c.minWidth / s, maxWidth: _need, minHeight: c.minHeight / s, maxHeight: c.maxHeight / s);

  @override
  void performLayout() {
    _scale = _scaleFor(constraints.maxWidth);
    child!.layout(_inner(constraints, _scale), parentUsesSize: true);
    size = constraints.constrain(child!.size * _scale);
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final s = _scaleFor(constraints.maxWidth);
    return constraints.constrain(child!.getDryLayout(_inner(constraints, s)) * s);
  }

  @override
  double computeMinIntrinsicWidth(double height) => 0;

  @override
  double computeMinIntrinsicHeight(double width) => child!.getMinIntrinsicHeight(math.max(width, _need)) * _scaleFor(width);

  @override
  double computeMaxIntrinsicHeight(double width) => child!.getMaxIntrinsicHeight(math.max(width, _need)) * _scaleFor(width);

  Matrix4 get _transform => Matrix4.diagonal3Values(_scale, _scale, 1);

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_scale == 1) {
      layer = null;
      return super.paint(context, offset);
    }
    layer = context.pushTransform(needsCompositing, offset, _transform, (c, o) => c.paintChild(child!, o), oldLayer: layer as TransformLayer?);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      result.addWithPaintTransform(transform: _transform, position: position, hitTest: (r, p) => child!.hitTest(r, position: p));

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) => transform.multiply(_transform);
}

/// The places of a [KeepWords] row.
enum RowPart { lead, main, side }

/// A row of [main] with [side] after it and [lead] before it, laid out so none of [main]'s words
/// breaks: when [main] would get less than [need] (its longest word, from [widestWord]), [lead] (a
/// decoration, such as an icon) is left out, and if that's not enough [side] goes under [main], at
/// its end. [main] takes the row's width left over, as in an [Expanded]. The parts are centred on
/// each other, or start at the [top].
class KeepWords extends SlottedMultiChildRenderObjectWidget<RowPart, RenderBox> {
  const KeepWords({super.key, required this.main, required this.need, this.side, this.lead, this.top = false});
  final bool top;
  final Widget main;
  final double need;
  final Widget? side, lead;

  @override
  Iterable<RowPart> get slots => RowPart.values;

  @override
  Widget? childForSlot(RowPart slot) => switch (slot) { RowPart.lead => lead, RowPart.main => main, RowPart.side => side };

  @override
  RenderKeepWords createRenderObject(BuildContext context) => RenderKeepWords(Directionality.of(context), need, top);

  @override
  void updateRenderObject(BuildContext context, RenderKeepWords renderObject) => renderObject
    ..direction = Directionality.of(context)
    ..need = need
    ..top = top;
}

class RenderKeepWords extends RenderBox with SlottedContainerRenderObjectMixin<RowPart, RenderBox> {
  RenderKeepWords(this._direction, this._need, [this._top = false]);

  bool _top;
  set top(bool t) {
    if (t == _top) return;
    _top = t;
    markNeedsLayout();
  }

  TextDirection _direction;
  set direction(TextDirection d) {
    if (d == _direction) return;
    _direction = d;
    markNeedsLayout();
  }

  double _need;
  set need(double n) {
    if (n == _need) return;
    _need = n;
    markNeedsLayout();
  }

  RenderBox? get _lead => childForSlot(RowPart.lead);
  RenderBox get _main => childForSlot(RowPart.main)!;
  RenderBox? get _side => childForSlot(RowPart.side);

  /// Whether the last layout left the lead out, and put the side under the main.
  bool leadOut = false, sideUnder = false;

  ({Size size, bool leadOut, bool sideUnder, Size lead, Size main, Size side}) _layout(BoxConstraints c, ChildLayouter layoutChild) {
    final loose = BoxConstraints(maxWidth: c.maxWidth, maxHeight: c.maxHeight);
    final lead = _lead == null ? Size.zero : layoutChild(_lead!, loose), side = _side == null ? Size.zero : layoutChild(_side!, loose);
    final need = _need;
    final width = c.maxWidth.isFinite ? c.maxWidth : lead.width + need + side.width;
    final sideUnder = need + side.width > width;
    final leadOut = _lead != null && (sideUnder || lead.width + need + side.width > width);
    final mainWidth = width - (leadOut ? 0 : lead.width) - (sideUnder ? 0 : side.width);
    final main = layoutChild(_main, BoxConstraints.tightFor(width: math.max(0, mainWidth)).enforce(BoxConstraints(maxHeight: c.maxHeight)));
    final height = sideUnder ? main.height + side.height : [if (!leadOut) lead.height, main.height, side.height].fold(0.0, math.max);
    return (size: c.constrain(Size(width, height)), leadOut: leadOut, sideUnder: sideUnder, lead: lead, main: main, side: side);
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) => _layout(constraints, ChildLayoutHelper.dryLayoutChild).size;

  @override
  void performLayout() {
    final l = _layout(constraints, ChildLayoutHelper.layoutChild);
    size = l.size;
    leadOut = l.leadOut;
    sideUnder = l.sideUnder;
    final rtl = _direction == TextDirection.rtl;
    double x(double from, double w) => rtl ? size.width - from - w : from;
    double y(double h) => _top ? 0 : (size.height - h) / 2;
    var at = 0.0;
    if (_lead != null && !leadOut) {
      _offset(_lead!, Offset(x(0, l.lead.width), y(l.lead.height)));
      at = l.lead.width;
    }
    final mainY = sideUnder ? 0.0 : y(l.main.height);
    _offset(_main, Offset(x(at, l.main.width), mainY));
    if (_side != null) {
      _offset(
          _side!,
          sideUnder
              ? Offset(x(size.width - l.side.width, l.side.width), l.main.height)
              : Offset(x(at + l.main.width, l.side.width), y(l.side.height)));
    }
  }

  static void _offset(RenderBox child, Offset to) => (child.parentData! as BoxParentData).offset = to;

  Iterable<RenderBox> get _shown => [if (!leadOut) ?_lead, _main, ?_side];

  @override
  double computeMinIntrinsicWidth(double height) => _need;

  @override
  double computeMaxIntrinsicWidth(double height) =>
      (_lead?.getMaxIntrinsicWidth(height) ?? 0) + _need + (_side?.getMaxIntrinsicWidth(height) ?? 0);

  @override
  double computeMinIntrinsicHeight(double width) => getDryLayout(BoxConstraints(maxWidth: width)).height;

  @override
  double computeMaxIntrinsicHeight(double width) => getDryLayout(BoxConstraints(maxWidth: width)).height;

  @override
  void paint(PaintingContext context, Offset offset) {
    for (final c in _shown) {
      context.paintChild(c, offset + (c.parentData! as BoxParentData).offset);
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    for (final c in _shown.toList().reversed) {
      final at = (c.parentData! as BoxParentData).offset;
      if (result.addWithPaintOffset(offset: at, position: position, hitTest: (r, p) => c.hitTest(r, position: p))) return true;
    }
    return false;
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) => _shown.forEach(visitor);

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    final o = (child.parentData! as BoxParentData).offset;
    transform.translateByDouble(o.dx, o.dy, 0, 1);
  }
}
