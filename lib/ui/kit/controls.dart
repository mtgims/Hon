part of 'kit.dart';

/// A button that does the page's main thing (filled accent) or another one (tonal). Capsules in
/// the iOS style, as Apple's prominent and glass buttons.
class AppButton extends StatelessWidget {
  final IconData? icon;
  final String label;
  final VoidCallback? onPressed;
  final bool prominent;
  const AppButton(this.icon, this.label, this.onPressed, {super.key, this.prominent = true});

  @override
  Widget build(BuildContext context) {
    final p = Palette(context);
    final style = !iosStyle(context)
        ? null
        : prominent
            ? FilledButton.styleFrom(
                shape: const StadiumBorder(),
                minimumSize: const Size(Glass.control, Glass.control),
                padding: const EdgeInsets.symmetric(horizontal: 20))
            : FilledButton.styleFrom(
                shape: const StadiumBorder(),
                minimumSize: const Size(Glass.control, Glass.control),
                padding: const EdgeInsets.symmetric(horizontal: 20),
                backgroundColor: p.s.onSurface.withValues(alpha: .08),
                foregroundColor: p.s.onSurface);
    final text = Text(label, maxLines: 1, overflow: TextOverflow.ellipsis);
    if (prominent) {
      return icon == null
          ? FilledButton(style: style, onPressed: onPressed, child: text)
          : FilledButton.icon(style: style, onPressed: onPressed, icon: Icon(icon), label: text);
    }
    return icon == null
        ? FilledButton.tonal(style: style, onPressed: onPressed, child: text)
        : FilledButton.tonalIcon(style: style, onPressed: onPressed, icon: Icon(icon), label: text);
  }
}

/// One of a few views or values. Material's segmented button, or Apple's capsule with a sliding
/// thumb in the iOS style.
class AppSegments<T> extends StatelessWidget {
  final List<(T, String)> segments;
  final T selected;
  final ValueChanged<T> onChanged;

  /// Drawn as high as a [PillButton], for a row of them.
  final bool pill;
  const AppSegments({super.key, required this.segments, required this.selected, required this.onChanged, this.pill = false});

  @override
  Widget build(BuildContext context) => iosStyle(context)
      ? _IosSegments<T>(segments: segments, selected: selected, onChanged: onChanged, reach: pill ? PillButton.reach(context) : 0)
      : SegmentedButton<T>(
          showSelectedIcon: false,
          segments: [for (final (v, l) in segments) ButtonSegment(value: v, label: Text(l))],
          selected: {selected},
          onSelectionChanged: (v) => onChanged(v.first),
        );
}

/// A desktop page's title with what it switches between beside it: segments, or a menu
/// ([asMenu]) where those don't fit.
class SwitchHeading<T> extends StatelessWidget {
  const SwitchHeading(this.title, {super.key, required this.segments, required this.selected, required this.onChanged, this.room = const [], this.asMenu = false});
  final String title;
  final List<(T, String)> segments;
  final T selected;
  final ValueChanged<T> onChanged;

  /// Labels a segment has to have room for besides its own, as when a count comes and goes.
  final List<String> room;
  final bool asMenu;

  static const _gap = 20.0;
  static TextStyle? _title(BuildContext context) => Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700);

  double _switch(BuildContext context) {
    final style = Theme.of(context).textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700);
    double of(String s) => measureText(context, s, style, maxLines: 1).width;
    if (asMenu) return (of(segments.firstWhere((s) => s.$1 == selected).$2) + 84).ceilToDouble();
    final widest = [for (final s in segments) s.$2, ...room].fold(0.0, (w, s) => math.max(w, of(s)));
    return ((widest + 40) * segments.length).ceilToDouble();
  }

  double widthIn(BuildContext context) => Pane.headingInset + measureText(context, title, _title(context), maxLines: 1).width.ceilToDouble() + _gap + _switch(context);

  @override
  Widget build(BuildContext context) => Row(children: [
        const SizedBox(width: Pane.headingInset),
        Text(title, maxLines: 1, style: _title(context)),
        const SizedBox(width: _gap),
        SizedBox(
          width: _switch(context),
          child: asMenu
              ? MenuButton(Icons.swap_horiz, segments.firstWhere((s) => s.$1 == selected).$2, label: segments.firstWhere((s) => s.$1 == selected).$2, () => [
                    for (final (v, l) in segments) MenuAct(l, () => onChanged(v), checked: v == selected),
                  ])
              : AppSegments(segments: segments, selected: selected, onChanged: onChanged),
        ),
      ]);
}

class _IosSegments<T> extends StatelessWidget {
  final List<(T, String)> segments;
  final T selected;
  final ValueChanged<T> onChanged;

  /// How far a touch reaches past the track, above and below; the track is a pill's height then.
  final double reach;
  const _IosSegments({super.key, required this.segments, required this.selected, required this.onChanged, this.reach = 0});

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), dark = Theme.of(context).brightness == Brightness.dark;
    final style = Theme.of(context).textTheme.labelLarge!;
    final on = style.copyWith(fontWeight: FontWeight.w600, color: p.s.onSurface);
    final off = style.copyWith(fontWeight: FontWeight.w500, color: p.s.onSurface);
    final at = math.max(0, segments.indexWhere((s) => s.$1 == selected));
    return LayoutBuilder(builder: (context, box) {
      // Equal segments, as wide as the longest label when nothing sets the width.
      var width = box.maxWidth;
      if (!width.isFinite) {
        final widest = segments.fold(0.0, (w, s) => math.max(w, measureText(context, s.$2, on, maxLines: 1).width));
        width = (widest + 32) * segments.length + 2 * Glass.inset;
      }
      final each = (width - 2 * Glass.inset) / segments.length;
      void pick(double dx) {
        final i = ((dx - Glass.inset) / each).floor().clamp(0, segments.length - 1);
        if (i == at) return;
        if (app.settings.b('ui.haptics')) HapticFeedback.selectionClick();
        onChanged(segments[i].$1);
      }

      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        // Each segment is named and tappable for screen readers on its own.
        excludeFromSemantics: true,
        onTapUp: (d) => pick(d.localPosition.dx),
        // The thumb follows a finger sliding along it.
        onHorizontalDragUpdate: (d) => pick(d.localPosition.dx),
        child: SizedBox(
          width: width,
          height: reach == 0 ? Glass.control : 40 + 2 * reach,
          // Only the thumb is inset: the segments under it take the whole height to be touched.
          child: Stack(children: [
            Positioned.fill(
              top: reach,
              bottom: reach,
              child: DecoratedBox(
                  decoration: ShapeDecoration(color: p.s.onSurface.withValues(alpha: dark ? .12 : .07), shape: const StadiumBorder())),
            ),
            AnimatedPositioned(
              duration: Motion.of(Motion.medium),
              curve: Curves.easeOutCubic,
              left: Glass.inset + at * each,
              top: Glass.inset + reach,
              bottom: Glass.inset + reach,
              width: each,
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  // Apple's dark thumb is a lighter grey than the track, not a surface colour.
                  color: dark ? Color.alphaBlend(p.s.onSurface.withValues(alpha: .2), p.s.surfaceContainerHighest) : p.s.surfaceContainerLowest,
                  shape: const StadiumBorder(),
                  shadows: [BoxShadow(color: Colors.black.withValues(alpha: dark ? .3 : .12), blurRadius: 6, offset: const Offset(0, 2))],
                ),
              ),
            ),
            Row(children: [
              for (final (i, (_, label)) in segments.indexed)
                Expanded(
                  child: Semantics(
                    button: true,
                    selected: i == at,
                    inMutuallyExclusiveGroup: true,
                    onTap: () => onChanged(segments[i].$1),
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: i == at ? on : off),
                      ),
                    ),
                  ),
                ),
            ]),
          ]),
        ),
      );
    });
  }
}

/// Something loading with no end known: Apple's activity indicator in the iOS style, Material's
/// ring otherwise. [size] fits it in a row.
/// A ring that spins, or fills to [value] when it's known. On a layer of its own, as is
/// [ProgressBar]: one that spins would otherwise repaint everything painted with it, every frame.
class Spinner extends StatelessWidget {
  final double? size, value, strokeWidth;
  final Color? color;
  const Spinner({super.key, this.size, this.color, this.value, this.strokeWidth});

  @override
  Widget build(BuildContext context) {
    final width = strokeWidth ?? (size == null ? 4.0 : 2.0);
    final ring = value != null
        ? CircularProgressIndicator(color: color, value: value, strokeWidth: width)
        : iosStyle(context)
            ? CircularProgressIndicator.adaptive(valueColor: color == null ? null : AlwaysStoppedAnimation(color!))
            : _Steps(CircularProgressIndicator.defaultAnimationDuration,
                (c) => CircularProgressIndicator(color: color, controller: c, strokeWidth: width));
    return RepaintBoundary(child: size == null ? ring : SizedBox.square(dimension: size, child: ring));
  }
}

/// A bar that fills to [value], or runs back and forth while it isn't known.
class ProgressBar extends StatelessWidget {
  final double? value, height;
  final BorderRadius? radius;
  final Color? color;
  const ProgressBar({super.key, this.value, this.height, this.radius, this.color});

  @override
  Widget build(BuildContext context) => RepaintBoundary(
      child: value != null
          ? LinearProgressIndicator(value: value, minHeight: height, borderRadius: radius, color: color)
          : _Steps(LinearProgressIndicator.defaultAnimationDuration,
              (c) => LinearProgressIndicator(controller: c, minHeight: height, borderRadius: radius, color: color)));
}

/// Runs an indicator that takes [whole] to come round, 30 times a second: with a ticker, a small
/// ring has the whole screen drawn again at the display's own rate for as long as it turns.
class _Steps extends StatefulWidget {
  const _Steps(this.whole, this.builder);
  final Duration whole;
  final Widget Function(AnimationController) builder;

  @override
  State<_Steps> createState() => _StepsState();
}

class _StepsState extends State<_Steps> with SingleTickerProviderStateMixin {
  static const _step = Duration(microseconds: Duration.microsecondsPerSecond ~/ 30);
  late final _at = AnimationController(vsync: this);
  Timer? _next;
  var _shown = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _shown = TickerMode.valuesOf(context).enabled;
    _next?.cancel();
    if (_shown) _wait();
  }

  void _wait() => _next = Timer(_step, () {
        _at.value = (_at.value + _step.inMicroseconds / widget.whole.inMicroseconds) % 1;
        // Once drawn: no frame comes while the app is in the background, and none is asked for.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _shown && !(_next?.isActive ?? false)) _wait();
        });
      });

  @override
  void dispose() {
    _next?.cancel();
    _at.dispose();
    super.dispose();
  }

  @override
  // Material's indicators run a ticker of their own even when given a controller.
  Widget build(BuildContext context) => TickerMode(enabled: false, child: widget.builder(_at));
}

/// Scrolls sideways on touch, wraps on desktop.
class ChipRow extends StatelessWidget {
  final List<Widget> children;
  const ChipRow(this.children, {super.key});
  @override
  Widget build(BuildContext context) => isDesktop(context)
      ? Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: children)
      : SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          clipBehavior: Clip.none,
          child: Row(spacing: 8, children: children),
        );
}
