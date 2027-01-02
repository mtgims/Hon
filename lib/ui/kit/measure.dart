part of 'kit.dart';

/// How [text] in [style] is laid out where [context] would draw it: the style resolved as [Text]
/// resolves it (the inherited style, the system's bold text), with the screen's text scale,
/// direction and locale, or the [textScaler] the [Text] is given. Text measured any other way can
/// come out narrower than it's drawn. `word` is the widest piece no line can end in.
({double width, double height, bool cut, double word}) measureText(BuildContext context, String text, TextStyle? style,
    {int? maxLines, double maxWidth = double.infinity, TextScaler? textScaler}) {
  final painter = DrawnText(context, scaler: textScaler).painter(text, style, maxLines: maxLines)..layout(maxWidth: maxWidth);
  final size = (width: painter.width, height: painter.height, cut: painter.didExceedMaxLines, word: painter.minIntrinsicWidth.ceilToDouble());
  painter.dispose();
  return size;
}

/// Text as a [Text] in [context] draws it, for what measures or paints it itself: many at a time
/// look their surroundings up once.
class DrawnText {
  DrawnText(BuildContext context, {TextScaler? scaler})
      : _inherited = DefaultTextStyle.of(context),
        _bold = MediaQuery.boldTextOf(context),
        direction = Directionality.maybeOf(context) ?? TextDirection.ltr,
        _locale = Localizations.maybeLocaleOf(context),
        _scaler = scaler ?? MediaQuery.textScalerOf(context),
        _heights = DefaultTextHeightBehavior.maybeOf(context);
  final DefaultTextStyle _inherited;
  final bool _bold;
  final TextDirection direction;
  final Locale? _locale;
  final TextScaler _scaler;
  final TextHeightBehavior? _heights;

  /// Not laid out yet, and the caller's to dispose of. [spans] follow [text]; not [scaled] it's an
  /// icon, which neither the text size nor bold text change.
  TextPainter painter(String text, TextStyle? style, {List<InlineSpan>? spans, int? maxLines, bool dots = false, bool scaled = true}) {
    var resolved = style == null || style.inherit ? _inherited.style.merge(style) : style;
    if (_bold && scaled) resolved = resolved.merge(const TextStyle(fontWeight: FontWeight.bold));
    return TextPainter(
      text: TextSpan(text: text, style: resolved, children: spans),
      textDirection: direction,
      locale: _locale,
      textScaler: scaled ? _scaler : TextScaler.noScaling,
      textWidthBasis: _inherited.textWidthBasis,
      textHeightBehavior: _inherited.textHeightBehavior ?? _heights,
      maxLines: maxLines,
      ellipsis: dots ? '\u2026' : null,
    );
  }
}

/// [base] (the screen's scaler unless given) made as much smaller as [text]'s longest word needs to
/// fit in [width]; [base] itself when every word fits.
TextScaler wordsFit(BuildContext context, String text, TextStyle? style, double width, {TextScaler? base}) {
  base ??= MediaQuery.textScalerOf(context);
  final widest = widestWord(context, text, style, textScaler: base);
  return widest <= width || width <= 0 ? base : _Shrunk(base, width / widest);
}

/// The width of [text]'s longest word, the narrowest it can be laid out without breaking one. A
/// line can also end after a hyphen or a slash, and anywhere in scripts written without spaces.
double widestWord(BuildContext context, String text, TextStyle? style, {TextScaler? textScaler}) =>
    // The engine finds the breaks between ideographs, but laid out without a width it leaves out
    // the ones after a hyphen or a slash.
    measureText(context, text.replaceAllMapped(_joined, (m) => '${m[0]} '), style, textScaler: textScaler).word;

/// The narrowest [text] can be laid out on [lines] lines without breaking a word.
double _narrowest(BuildContext context, String text, TextStyle? style, int lines) {
  bool fits(double width) => !measureText(context, text, style, maxLines: lines, maxWidth: width).cut;
  var least = widestWord(context, text, style);
  if (fits(least)) return least;
  var most = measureText(context, text, style).width.ceilToDouble();
  while (most - least > 1) {
    final width = (least + most) / 2;
    fits(width) ? most = width : least = width;
  }
  return most;
}

final _joined = RegExp(r'(?<=\p{L})[-–—/](?=\p{L})', unicode: true);

/// The least a title's text is scaled by for a word to fit: to 0.7 of its size without the screen's
/// text scale. A word longer than that breaks, at full size.
double _leastTitle(BuildContext context, TextStyle? style, TextScaler scaler) {
  final size = style?.fontSize ?? DefaultTextStyle.of(context).style.fontSize ?? 14;
  return .7 * size / scaler.scale(size);
}

/// [wordsFit] for a title, whose words can be of any length.
TextScaler titleFits(BuildContext context, String text, TextStyle? style, double width) {
  final base = MediaQuery.textScalerOf(context), by = width / widestWord(context, text, style);
  return by >= 1 || by < _leastTitle(context, style, base) ? base : _Shrunk(base, by);
}

/// A comic's title on up to [maxLines] lines, drawn a little smaller when a word of it doesn't fit
/// its width, so it doesn't break.
class TitleText extends StatelessWidget {
  const TitleText(this.text, {super.key, this.style, this.maxLines, this.textAlign});
  final String text;
  final TextStyle? style;
  final int? maxLines;
  final TextAlign? textAlign;

  @override
  Widget build(BuildContext context) => _Shrink(
      need: widestWord(context, text, style),
      least: _leastTitle(context, style, MediaQuery.textScalerOf(context)),
      child: Text(text, style: style, maxLines: maxLines, textAlign: textAlign, overflow: maxLines == null ? null : TextOverflow.ellipsis));
}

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
/// word of it wouldn't fit the slot, so no word breaks, or all of it on its lines. One of a single
/// line is cut at its end instead.
class SlotLabel extends StatelessWidget {
  const SlotLabel(this.text, {super.key, this.style, this.maxLines = 2, this.textAlign = TextAlign.center});
  final String text;
  final TextStyle? style;
  final int maxLines;
  final TextAlign textAlign;

  @override
  Widget build(BuildContext context) => _Shrink(
      need: maxLines == 1 ? widestWord(context, text, style) : _narrowest(context, text, style, maxLines),
      child: Text(text, style: style, maxLines: maxLines, textAlign: textAlign, overflow: TextOverflow.ellipsis));
}

/// Lays [child] out at least [need] wide, and draws it scaled down to the width it's given; as it is
/// when that's a scale under [least].
class _Shrink extends SingleChildRenderObjectWidget {
  const _Shrink({required this.need, this.least = 0, required super.child});
  final double need, least;

  @override
  _RenderShrink createRenderObject(BuildContext context) => _RenderShrink(need, least);

  @override
  void updateRenderObject(BuildContext context, _RenderShrink renderObject) => renderObject
    ..need = need
    ..least = least;
}

class _RenderShrink extends RenderProxyBox {
  _RenderShrink(this._need, this._least);

  double _need;
  set need(double n) {
    if (n == _need) return;
    _need = n;
    markNeedsLayout();
  }

  double _least;
  set least(double l) {
    if (l == _least) return;
    _least = l;
    markNeedsLayout();
  }

  double _scale = 1;

  double _scaleFor(double width) => width.isFinite && width < _need && width > 0 && width / _need >= _least ? width / _need : 1;

  BoxConstraints _inner(BoxConstraints c, double s) =>
      s == 1 ? c : BoxConstraints(minWidth: math.min(c.minWidth / s, _need), maxWidth: _need, minHeight: c.minHeight / s, maxHeight: c.maxHeight / s);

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
  double computeMinIntrinsicHeight(double width) => child!.getMinIntrinsicHeight(width / _scaleFor(width)) * _scaleFor(width);

  @override
  double computeMaxIntrinsicHeight(double width) => child!.getMaxIntrinsicHeight(width / _scaleFor(width)) * _scaleFor(width);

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
