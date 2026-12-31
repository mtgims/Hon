part of 'kit.dart';

bool _toggle(Widget w) => w is AppSwitch || (w is Tooltip && w.child is AppSwitch);

/// About how wide [barActions] is in the iOS style, before it's laid out.
double barActionsWidth(List<Widget> actions) => actions.fold(0.0, (a, w) => a + (_toggle(w) ? 52 + 8 : Glass.control));

/// A page bar's buttons: in one glass capsule in the iOS style, switches beside it as on iOS.
Widget barActions(BuildContext context, List<Widget> actions) {
  if (!iosStyle(context) || actions.isEmpty) return Row(mainAxisSize: MainAxisSize.min, children: actions);
  final buttons = [for (final a in actions) if (!_toggle(a)) a];
  return Row(mainAxisSize: MainAxisSize.min, spacing: 8, children: [
    for (final a in actions) if (_toggle(a)) a,
    if (buttons.isNotEmpty) GlassGroup(buttons, blur: false),
  ]);
}

/// iOS style: an app bar's back chevron in a glass circle (with [Glass.leadingWidth]). Null
/// otherwise, for the platform's own.
Widget? glassBack(BuildContext context, {VoidCallback? onPressed}) =>
    iosStyle(context) ? Center(child: GlassGroup([BackButton(onPressed: onPressed)], blur: false)) : null;

/// The "more" button's icon: ⋯ as Apple draws it in the iOS style, ⋮ otherwise.
IconData moreIcon(BuildContext context) => iosStyle(context) ? Icons.more_horiz : Icons.more_vert;

/// Content fading out as it scrolls under the page bar (iOS's scroll edge effect), once the
/// page has been scrolled.
class EdgeFade extends StatefulWidget {
  final Widget child;

  /// How far the list scrolls before anything of it passes under the bar, 0 when not given.
  final ValueGetter<double>? from;
  const EdgeFade({super.key, this.from, required this.child});
  @override
  State<EdgeFade> createState() => _EdgeFadeState();
}

class _EdgeFadeState extends State<EdgeFade> {
  var _on = false;

  @override
  Widget build(BuildContext context) {
    final bg = Theme.of(context).scaffoldBackgroundColor;
    return NotificationListener<ScrollUpdateNotification>(
      onNotification: (n) {
        // Lists inside a page view report from one level down; swiping to another page starts over.
        final on = n.metrics.axis == Axis.vertical ? n.metrics.pixels > (widget.from?.call() ?? 0) : false;
        if (on != _on && (n.metrics.axis == Axis.vertical || !on)) setState(() => _on = on);
        return false;
      },
      child: Stack(fit: StackFit.passthrough, children: [
        widget.child,
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: Glass.edgeFade,
          child: IgnorePointer(
            child: AnimatedOpacity(
              duration: Motion.of(Motion.fast),
              opacity: _on ? 1 : 0,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [bg, bg.withValues(alpha: 0)]),
                ),
              ),
            ),
          ),
        ),
      ]),
    );
  }
}

/// A tab bar's indicator as a capsule a little inside the tab, as Apple's scrolling tabs.
class CapsuleIndicator extends Decoration {
  final Color color;
  const CapsuleIndicator(this.color);
  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) => _CapsulePainter(color);
}

class _CapsulePainter extends BoxPainter {
  final Color color;
  _CapsulePainter(this.color);
  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration cfg) {
    final r = (offset & cfg.size!).deflate(Glass.inset * 2);
    canvas.drawRRect(RRect.fromRectAndRadius(r, Radius.circular(r.height / 2)), Paint()..color = color);
  }
}

/// A tab's press as a pill around its name, clear of the line under the tabs. It draws in
/// [color] rather than the ink's own, which [tabPress] leaves clear.
class PillPress extends InteractiveInkFeatureFactory {
  final Color color;
  const PillPress(this.color);

  @override
  InteractiveInkFeature create({
    required MaterialInkController controller,
    required RenderBox referenceBox,
    required Offset position,
    required Color color,
    required TextDirection textDirection,
    bool containedInkWell = false,
    RectCallback? rectCallback,
    BorderRadius? borderRadius,
    ShapeBorder? customBorder,
    double? radius,
    VoidCallback? onRemoved,
  }) =>
      Motion.on
          ? _Pill(this.color, controller: controller, referenceBox: referenceBox, color: color, onRemoved: onRemoved)
          : NoSplash(controller: controller, referenceBox: referenceBox, color: color, onRemoved: onRemoved);

  @override
  bool operator ==(Object other) => other is PillPress && other.color == color;
  @override
  int get hashCode => color.hashCode;
}

class _Pill extends InteractiveInkFeature {
  final Color fill;
  late final AnimationController _fade;
  bool _over = false;

  _Pill(this.fill, {required super.controller, required super.referenceBox, required super.color, super.onRemoved}) {
    _fade = AnimationController(vsync: controller.vsync, duration: Motion.fast)
      ..addListener(controller.markNeedsPaint)
      ..addStatusListener(_step)
      ..forward();
    controller.addInkFeature(this);
  }

  // A quick tap lets go before the pill is in: it still shows whole, then leaves.
  void _step(AnimationStatus s) {
    if (s == AnimationStatus.completed && _over) _fade.reverse();
    if (s == AnimationStatus.dismissed) dispose();
  }

  void _end() {
    if (_over) return;
    _over = true;
    if (_fade.isCompleted) _fade.reverse();
  }

  @override
  void confirm() => _end();
  @override
  void cancel() => _end();

  @override
  void dispose() {
    _fade.dispose();
    super.dispose();
  }

  @override
  void paintFeature(Canvas canvas, Matrix4 transform) {
    final s = referenceBox.size;
    // The bar leaves 2 under the name for its line.
    final r = Rect.fromLTRB(4, 5, s.width - 4, s.height - 7);
    canvas
      ..save()
      ..transform(transform.storage)
      ..drawRRect(RRect.fromRectAndRadius(r, Radius.circular(r.height / 2)), Paint()..color = fill.withValues(alpha: fill.a * _fade.value))
      ..restore();
  }
}

/// Under the pointer or the keyboard's focus. A press adds nothing: [PillPress] draws it.
WidgetStateProperty<Color?> tabPress(ColorScheme c, {bool pressed = false}) => WidgetStateProperty.resolveWith((s) =>
    pressed && s.contains(WidgetState.pressed)
        ? c.primary.withValues(alpha: .16)
        : s.contains(WidgetState.focused)
            ? c.onSurface.withValues(alpha: .1)
            : s.contains(WidgetState.hovered)
                ? c.onSurface.withValues(alpha: .07)
                : Colors.transparent);

/// Icon buttons floating on glass, as iOS bar buttons: a circle for one, one capsule for several.
class GlassGroup extends StatelessWidget {
  final List<Widget> children;
  /// Off on an opaque bar: see [glass].
  final bool blur;
  /// Of each button, and the group's height.
  final double size;
  const GlassGroup(this.children, {super.key, this.blur = true, this.size = Glass.control});

  @override
  Widget build(BuildContext context) {
    final one = children.length == 1;
    return glass(
      context,
      one ? const CircleBorder() : const StadiumBorder(),
      height: size,
      width: one ? size : null,
      shadow: .12,
      blur: blur,
      child: Material(
        type: MaterialType.transparency,
        child: IconButtonTheme(
          data: IconButtonThemeData(
            style: IconButton.styleFrom(
              fixedSize: Size.square(size),
              minimumSize: Size.square(size),
              padding: EdgeInsets.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              iconSize: 22,
              foregroundColor: Palette(context).s.onSurface,
            ),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: children),
        ),
      ),
    );
  }
}
