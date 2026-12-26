part of 'kit.dart';

/// A tag: smaller than a button, with a 48 dp target on touch.
class SmallChip extends StatelessWidget {
  const SmallChip(this.label,
      {super.key, this.onTap, this.onLongPress, this.onSecondaryTapUp, this.color, this.textColor, this.leading});
  final String label;
  final VoidCallback? onTap, onLongPress;
  final GestureTapUpCallback? onSecondaryTapUp;
  final Color? color, textColor;
  final Widget? leading;

  static EdgeInsets _gap(bool desk) => desk ? EdgeInsets.zero : const EdgeInsets.symmetric(horizontal: 4, vertical: 8);
  static EdgeInsets _padding(bool desk) =>
      desk ? const EdgeInsets.symmetric(horizontal: 9, vertical: 5) : const EdgeInsets.symmetric(horizontal: 12, vertical: 6);
  static TextStyle? _style(BuildContext context) => Theme.of(context).textTheme.labelLarge;

  /// Between chips side by side and between rows; on touch their targets already touch.
  static double spacing(BuildContext context) => isDesktop(context) ? 6 : 0;

  /// The height of one row of chips.
  static double rowHeight(BuildContext context) {
    final desk = isDesktop(context);
    final line = measureText(context, 'A', _style(context)).height;
    return line + _padding(desk).vertical + _gap(desk).vertical;
  }

  /// How wide a chip with [label] is laid out, with [leading] the width of what goes before it.
  static double widthOf(BuildContext context, String label, {double leading = 0}) {
    final desk = isDesktop(context);
    return measureText(context, label, _style(context)).width + (leading > 0 ? leading + 4 : 0) + _padding(desk).horizontal + _gap(desk).horizontal;
  }

  /// How many of [count] chips, [width] giving each one's, fit in [rows] rows of a [Wrap] [maxWidth]
  /// wide spaced by [spacing], and how many rows they take.
  static (int fit, int rows) fit(BuildContext context, int count, double Function(int i) width, double maxWidth, int rows) {
    final gap = spacing(context);
    var row = 0, used = 0.0;
    for (var i = 0; i < count; i++) {
      final w = width(i);
      if (used > 0 && used + gap + w > maxWidth) {
        if (row + 1 >= rows) return (i, rows);
        row++;
        used = 0;
      }
      used += (used > 0 ? gap : 0) + w;
    }
    return (count, count == 0 ? 0 : row + 1);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), desk = isDesktop(context), gap = _gap(desk);
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        // Rounded without clipping: a clip per chip, hundreds on a long series, made scrolling lag.
        customBorder: _Inset(gap, Radii.sm),
        onTap: onTap,
        onLongPress: onLongPress,
        onSecondaryTapUp: onSecondaryTapUp,
        child: Padding(
          padding: gap,
          child: Ink(
            decoration: BoxDecoration(color: color ?? p.raised, borderRadius: BorderRadius.circular(Radii.sm)),
            padding: _padding(desk),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (leading != null) ...[leading!, const SizedBox(width: 4)],
              // A name longer than the row (several people a site gives as one) wraps inside the chip.
              Flexible(child: Text(label, style: _style(context)?.copyWith(color: textColor ?? p.s.onSurface))),
            ]),
          ),
        ),
      ),
    );
  }
}

/// A rounded rectangle [inset] inside the box, so ink stays on the chip, not its margin.
class _Inset extends ShapeBorder {
  final EdgeInsets inset;
  final double radius;
  const _Inset(this.inset, this.radius);
  RRect _r(Rect r) => RRect.fromRectAndRadius(inset.deflateRect(r), Radius.circular(radius));
  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.zero;
  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) => Path()..addRRect(_r(rect));
  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) => Path()..addRRect(_r(rect));
  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {}
  @override
  ShapeBorder scale(double t) => _Inset(inset * t, radius * t);
}

/// A chevron centred under what it folds: down to open it, up to fold it again.
class FoldLink extends StatelessWidget {
  const FoldLink({super.key, required this.open, required this.onPressed});
  final bool open;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Center(
        child: IconButton(
          tooltip: open ? tr('Less') : tr('More'),
          visualDensity: isDesktop(context) ? VisualDensity.compact : null,
          color: Palette(context).muted,
          icon: Icon(open ? Icons.keyboard_arrow_up_rounded : Icons.keyboard_arrow_down_rounded),
          onPressed: onPressed,
        ),
      );
}

/// Text cut at [limit] characters, at a word, until opened; opened, it can close again.
class FoldText extends StatefulWidget {
  const FoldText(this.text, {super.key, required this.limit, this.style});
  final String text;
  final int limit;
  final TextStyle? style;

  /// [text] cut at a space before [limit], or at [limit] when there's none near it.
  static String cut(String text, int limit) {
    if (text.length <= limit) return text;
    final space = text.lastIndexOf(RegExp(r'\s'), limit);
    return '${text.substring(0, space > limit * .6 ? space : limit).trimRight()}…';
  }

  @override
  State<FoldText> createState() => _FoldTextState();
}

class _FoldTextState extends State<FoldText> {
  var open = false;

  @override
  Widget build(BuildContext context) {
    final long = widget.text.length > widget.limit;
    Widget text = SelectableText(open || !long ? widget.text : FoldText.cut(widget.text, widget.limit), style: widget.style);
    // Cut short, its last line fades out over the chevron, as the chips' last row does.
    if (long && !open) text = FadeOut(fade: measureText(context, 'A', widget.style).height, child: text);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      text,
      if (long) FoldLink(open: open, onPressed: () => setState(() => open = !open)),
    ]);
  }
}

/// A page's title, cut to [lines]: a tap shows all of it, another cuts it again. One that fits can
/// be selected right away.
class FoldTitle extends StatefulWidget {
  const FoldTitle(this.text, {super.key, required this.lines, this.style});
  final String text;
  final int lines;
  final TextStyle? style;

  @override
  State<FoldTitle> createState() => _FoldTitleState();
}

class _FoldTitleState extends State<FoldTitle> {
  var open = false;

  void _toggle() => setState(() => open = !open);

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final scaler = titleFits(context, widget.text, widget.style, box.maxWidth);
        final long = measureText(context, widget.text, widget.style, maxLines: widget.lines, maxWidth: box.maxWidth, textScaler: scaler).cut;
        if (!long || open) return SelectableText(widget.text, style: widget.style, textScaler: scaler, onTap: long ? _toggle : null);
        return GestureDetector(
          onTap: _toggle,
          child: Text(widget.text, style: widget.style, textScaler: scaler, maxLines: widget.lines, overflow: TextOverflow.ellipsis),
        );
      });
}

/// A row of chips of one kind, under or beside its [label].
class ChipGroup {
  const ChipGroup({this.label, required this.count, required this.width, required this.chip});
  final String? label;
  final int count;

  /// The laid-out width of chip [i], from [SmallChip.widthOf].
  final double Function(BuildContext context, int i) width;
  final Widget Function(int i) chip;
}

/// Groups of chips cut to [rows] rows until More: only the chips that fit are built, and the last
/// row fades out. Each group starts a row of its own.
class FoldChips extends StatefulWidget {
  const FoldChips({super.key, required this.groups, required this.rows, this.labelWidth});
  final List<ChipGroup> groups;
  final int rows;

  /// Labels go beside their chips, in a column this wide; above them when null.
  final double? labelWidth;

  @override
  State<FoldChips> createState() => _FoldChipsState();
}

class _FoldChipsState extends State<FoldChips> {
  var open = false;

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), text = Theme.of(context).textTheme, desk = isDesktop(context);
    // Chips on touch answer a few pixels around themselves; reaching past the edges by that much
    // lines the chips up with the text around them.
    final reach = SmallChip._gap(desk).left;
    final spacing = SmallChip.spacing(context);
    return WidthBuilder(builder: (context, width) {
      final room = width - (widget.labelWidth ?? 0) + 2 * reach - 1;
      var left = widget.rows;
      final fits = <int>[];
      for (final g in widget.groups) {
        if (left <= 0) break;
        final (fit, used) = SmallChip.fit(context, g.count, (i) => g.width(context, i), room, left);
        fits.add(fit);
        left -= used;
      }
      final cut = fits.length < widget.groups.length || fits.last < widget.groups[fits.length - 1].count;
      final shown = open ? widget.groups.length : fits.length;
      Widget wrap(ChipGroup g, int n, bool fade) {
        // A repaint boundary per chip: hundreds of tags repainted every frame made long series lag,
        // and one layer for all of them was too big for the phone and stayed blank.
        Widget w = Wrap(spacing: spacing, runSpacing: spacing, children: [for (var i = 0; i < n; i++) RepaintBoundary(child: g.chip(i))]);
        if (fade) w = FadeOut(fade: SmallChip.rowHeight(context), child: w);
        return OverflowBox(
            minWidth: 0, maxWidth: room + 1, alignment: AlignmentDirectional.centerStart, fit: OverflowBoxFit.deferToChild,
            child: Transform.translate(offset: Offset(-reach, 0), child: w));
      }

      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (var k = 0; k < shown; k++) ...[
          if (k > 0) const SizedBox(height: Gaps.min),
          Builder(builder: (context) {
            final g = widget.groups[k];
            final chips = wrap(g, open ? g.count : fits[k], !open && cut && k == shown - 1);
            final label = g.label;
            if (label == null) return chips;
            final muted = text.labelMedium?.copyWith(color: p.muted);
            return widget.labelWidth == null
                ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(label, style: muted), chips])
                : Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    SizedBox(
                        width: widget.labelWidth,
                        child: Padding(padding: EdgeInsets.only(top: SmallChip._gap(desk).top + SmallChip._padding(desk).top), child: Text(label, style: muted))),
                    Expanded(child: chips),
                  ]);
          }),
        ],
        if (cut) FoldLink(open: open, onPressed: () => setState(() => open = !open)),
      ]);
    });
  }
}

/// [child] with its last [fade] pixels fading out: the last row of chips cut short.
class FadeOut extends StatelessWidget {
  const FadeOut({super.key, required this.fade, required this.child});
  final double fade;
  final Widget child;

  @override
  Widget build(BuildContext context) => ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (box) => LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: const [Colors.black, Colors.black, Colors.transparent],
          stops: [0, ((box.height - fade) / box.height).clamp(0.0, 1.0), 1],
        ).createShader(box),
        child: child,
      );
}
