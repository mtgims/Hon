import 'dart:math' as math;

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:material_ui/material_ui.dart';

import '../core/l10n.dart';
import '../core/reading.dart';
import '../sources/source.dart';
import 'kit/kit.dart';
import 'tokens.dart';
import 'widgets.dart';

/// Between two chapters in the reader: the next one's name. Past the first or last one: what was
/// finished, what comes next, and how that one is coming along.
class ChapterGap extends StatelessWidget {
  final Reading reading;
  final GapSlot gap;
  final Color background;
  const ChapterGap(this.reading, this.gap, {super.key, required this.background});

  @override
  Widget build(BuildContext context) {
    final fg = background.computeLuminance() > .5 ? Colors.black87 : Colors.white;
    final dim = fg.withValues(alpha: .65);
    final text = Theme.of(context).textTheme;
    final (before, after) = (gap.before, gap.after);
    // Past an end: the edge says what lies there.
    final d = after == null ? 1 : before == null ? -1 : 0;
    final edge = d == 0 ? null : reading.edge(d);
    final other = edge?.link?.label;
    Widget muted(String t) => Text(t, textAlign: TextAlign.center, style: text.bodyMedium?.copyWith(color: dim));
    if (d == 0) return _Name(after!.label, tr('Finished: {chapter}', {'chapter': before!.label}), fg);
    final title = switch (d) {
      < 0 => after!.label,
      _ => other != null && reading.runsOn ? tr('Next: {chapter}', {'chapter': other}) : null,
    };
    final lines = <Widget>[
      if (before != null) muted(tr('Finished: {chapter}', {'chapter': before.label})),
      if (d < 0 && other != null && reading.runsOn) muted(tr('Previous: {chapter}', {'chapter': other})),
      if (title != null) ...[
        if (before != null || d < 0 && other != null && reading.runsOn) const SizedBox(height: 6),
        TitleText(title, textAlign: TextAlign.center, style: text.titleMedium?.copyWith(color: fg, fontWeight: FontWeight.w600)),
      ],
    ];
    final state = edge?.state;
    final Widget below;
    if (state == null) {
      below = const SizedBox.shrink();
    } else if (state == EdgeState.none) {
      below = Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Text(d > 0 ? tr('No next chapter') : tr('No previous chapter'), textAlign: TextAlign.center, style: text.titleMedium?.copyWith(color: fg)),
      );
    } else if (state == EdgeState.failed) {
      below = Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text('${edge!.error}', textAlign: TextAlign.center, maxLines: 3, overflow: TextOverflow.ellipsis, style: text.bodyMedium?.copyWith(color: dim)),
          const SizedBox(height: 10),
          FilledButton.tonal(onPressed: () => reading.retry(d), child: Text(tr('Retry'))),
        ]),
      );
    } else if (state == EdgeState.found && !reading.runsOn) {
      // Reading stops here: going on is the reader's choice.
      below = Padding(
        padding: const EdgeInsets.only(top: 12),
        child: FilledButton.icon(
          icon: Icon(d > 0 ? Icons.skip_next : Icons.skip_previous),
          label: Text(tr(d > 0 ? 'Next: {chapter}' : 'Previous: {chapter}', {'chapter': other ?? ''}), maxLines: 1, overflow: TextOverflow.ellipsis),
          onPressed: () => reading.open(d),
        ),
      );
    } else {
      below = Padding(padding: const EdgeInsets.only(top: 16), child: Spinner(color: dim));
    }
    return Semantics(
      container: true,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 16),
          child: Column(mainAxisSize: MainAxisSize.min, children: [...lines, below]),
        ),
      ),
    );
  }
}

List<Shadow> _around(Color text) => [Shadow(color: (text == Colors.white ? Colors.black : Colors.white).withValues(alpha: .6), blurRadius: 16)];

class _Name extends StatelessWidget {
  final String name, under;
  final Color color;
  const _Name(this.name, this.under, this.color);

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme, wide = MediaQuery.sizeOf(context).width >= 700, shadows = _around(color);
    return Semantics(
      container: true,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 16),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TitleText(name,
                maxLines: 3,
                textAlign: TextAlign.center,
                style: (wide ? text.headlineLarge : text.headlineMedium)?.copyWith(color: color, fontWeight: FontWeight.w700, shadows: shadows)),
            const SizedBox(height: 6),
            Text(under,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: text.bodyLarge?.copyWith(color: color.withValues(alpha: .85), shadows: shadows)),
          ]),
        ),
      ),
    );
  }
}

/// The name of the chapter just turned to: in the empty room [beside] its page, or small over the
/// bottom where there is none.
class ChapterCue extends StatelessWidget {
  final ReadChapter chapter;
  final double beside;
  final Color background;
  const ChapterCue(this.chapter, {super.key, required this.beside, required this.background});

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme, foot = MediaQuery.viewPaddingOf(context).bottom + 32;
    final big = text.headlineLarge?.copyWith(fontWeight: FontWeight.w700);
    final pages = plural(chapter.count, '1 page', '{n} pages'), room = beside - 72;
    if (room >= 140 && widestWord(context, chapter.label, big) <= room) {
      final color = background.computeLuminance() > .5 ? Colors.black87 : Colors.white, shadows = _around(color);
      return Semantics(
        liveRegion: true,
        container: true,
        child: Align(
          alignment: Alignment.bottomLeft,
          child: Padding(
            padding: EdgeInsets.only(left: 40, bottom: foot),
            child: SizedBox(
              width: room,
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(chapter.label, maxLines: 4, overflow: TextOverflow.ellipsis, style: big?.copyWith(color: color, shadows: shadows)),
                const SizedBox(height: 4),
                Text(pages, style: text.bodyLarge?.copyWith(color: color.withValues(alpha: .85), shadows: shadows)),
              ]),
            ),
          ),
        ),
      );
    }
    return Semantics(
      liveRegion: true,
      container: true,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Padding(
          padding: EdgeInsets.fromLTRB(32, 0, 32, foot),
          child: DecoratedBox(
            decoration: BoxDecoration(color: Colors.black.withValues(alpha: .72), borderRadius: BorderRadius.circular(Radii.md)),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
              child: TitleText(chapter.label,
                  maxLines: 2, textAlign: TextAlign.center, style: text.titleMedium?.copyWith(color: Colors.white, fontWeight: FontWeight.w600)),
            ),
          ),
        ),
      ),
    );
  }
}

/// The pages on screen when the reader closed, kept decoded so the chapter opens on them again at
/// once: the image cache has room for about one long strip, and drops the page being read before
/// the ones loaded ahead. Let go when another reader shows or Hon goes to the background.
abstract final class LastShown {
  static final _held = <(ImageStream, ImageStreamListener)>[];
  static AppLifecycleListener? _hidden;

  static void keep(Iterable<ImageProvider> pages) {
    drop();
    for (final page in pages) {
      final key = page.obtainKey(ImageConfiguration.empty);
      if (key is! SynchronousFuture<Object>) continue;
      late ImageCacheStatus there;
      key.then((k) => there = PaintingBinding.instance.imageCache.statusForKey(k));
      if (there.pending || there.untracked) continue;
      final listener = ImageStreamListener((info, _) => info.dispose(), onError: (_, _) {});
      _held.add((page.resolve(ImageConfiguration.empty)..addListener(listener), listener));
    }
    if (_held.isNotEmpty) _hidden = AppLifecycleListener(onHide: drop);
  }

  static void drop() {
    for (final (stream, listener) in _held) {
      stream.removeListener(listener);
    }
    _held.clear();
    _hidden?.dispose();
    _hidden = null;
  }
}

class ReaderPageImage extends StatefulWidget {
  final ImageProvider provider;
  final BoxFit fit;

  /// The box has the page's own shape; until then the picture isn't drawn in it.
  final bool ready;
  final double? width, height;
  final String label;
  final Source? source;
  final void Function(ImageInfo info) onSize;
  final VoidCallback onRetry;

  /// Sources with the same gallery, offered when this one doesn't have it.
  final List<Source> elsewhere;
  final void Function(Source) onElsewhere;
  const ReaderPageImage(
      {super.key,
      required this.provider,
      required this.fit,
      required this.ready,
      this.width,
      this.height,
      required this.label,
      this.source,
      required this.onSize,
      required this.onRetry,
      this.elsewhere = const [],
      required this.onElsewhere});
  @override
  State<ReaderPageImage> createState() => _ReaderPageImageState();
}

class _ReaderPageImageState extends State<ReaderPageImage> {
  ImageStream? _stream;
  bool _drawn = false;
  late final _listener = ImageStreamListener((i, _) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onSize(i);
      i.dispose();
    });
  }, onError: (_, _) {});

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _stream?.removeListener(_listener);
    _stream = widget.provider.resolve(createLocalImageConfiguration(context))..addListener(_listener);
  }

  @override
  void dispose() {
    _stream?.removeListener(_listener);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Image(
        image: widget.provider,
        fit: widget.fit,
        width: widget.width,
        height: widget.height,
        gaplessPlayback: true,
        filterQuality: FilterQuality.medium,
        // Switching to the sharp copy when zooming starts over at no frame, while the old
        // picture stays: only the first load shows the spinner.
        frameBuilder: (_, child, frame, sync) => (_drawn |= frame != null || sync) && widget.ready
            ? child
            : LayoutBuilder(
                // A thin strip has room for the spinner alone.
                builder: (_, box) => box.maxHeight < 160
                    ? const Center(child: FittedBox(fit: BoxFit.scaleDown, child: Spinner()))
                    : Center(
                        child: Padding(
                          padding: const EdgeInsets.all(40),
                          child: Column(mainAxisSize: MainAxisSize.min, children: [
                            const Spinner(),
                            const SizedBox(height: 10),
                            Text(widget.label, style: const TextStyle(color: Colors.white60)),
                            if (widget.source != null) ...[
                              const SizedBox(height: 6),
                              WaitLine(widget.source, style: const TextStyle(color: Colors.white60)),
                            ],
                          ]),
                        ),
                      ),
              ),
        errorBuilder: (_, e, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(tr('Page {page}: {error}', {'page': widget.label, 'error': e}), textAlign: TextAlign.center, style: const TextStyle(color: Colors.white60)),
              const SizedBox(height: 8),
              Wrap(alignment: WrapAlignment.center, spacing: Gaps.min, runSpacing: Gaps.min, children: [
                if (e is SourceException && e.code == 'notFound')
                  for (final s in widget.elsewhere)
                    FilledButton(onPressed: () => widget.onElsewhere(s), child: Text(tr('Open in {site}', {'site': s.name}))),
                FilledButton.tonal(onPressed: widget.onRetry, child: Text(tr('Retry'))),
              ]),
            ]),
          ),
        ),
      );
}

/// How long a tap waits for a finger to land again before it acts, so a double-tap doesn't show
/// the bars on its way.
const tapHold = Duration(milliseconds: 180);

/// A zoom on its way: [run] calls its step with 0 to 1, eased, until it arrives.
class Glide {
  final VoidCallback onEnd;
  final AnimationController _c;
  void Function(double)? _step;

  Glide(TickerProvider vsync, {required this.onEnd}) : _c = AnimationController(vsync: vsync, duration: Motion.slow) {
    _c
      ..addListener(() => _step?.call(Curves.easeOutCubic.transform(_c.value)))
      ..addStatusListener((s) => s == AnimationStatus.completed ? _end() : null);
  }

  bool get moving => _step != null;

  void run(void Function(double) step) {
    _step = step;
    Motion.on ? _c.forward(from: 0) : settle();
  }

  /// Arrives now: a finger is about to move what it moves.
  void settle() {
    final step = _step;
    if (step == null) return;
    _c.stop();
    step(1);
    _end();
  }

  /// Stays where it got to.
  void stop() {
    _c.stop();
    _step = null;
  }

  void _end() {
    if (_step == null) return;
    _step = null;
    onEnd();
  }

  void dispose() => _c.dispose();
}

/// The scale [v] of the way from [a] to [b], growing by the same factor all along.
double zoomBetween(double a, double b, double v) => v == 1 ? b : a * math.pow(b / a, v);

/// Which page's zoom view the zoom keys move: the one on screen.
class ZoomTarget {
  PageZoomState? page;
}

class PageZoom extends StatefulWidget {
  final ZoomTarget? active;
  final Widget child;
  final double level;
  final bool wheel;

  /// Zoomed in or not, and whether it's still moving.
  final void Function(bool zoomed, bool moving) onZoom;

  /// A tap, and what a double-tap there does.
  final void Function(TapUpDetails, VoidCallback zoom) onTap;
  final Size? content; // a page bigger than the screen, moved by the zoom view; null: the screen
  final Size view;
  final bool rtl;

  /// Opens at the page's end: it was turned back to.
  final bool fromEnd;
  const PageZoom({super.key, this.active, this.content, required this.view, this.rtl = false, this.fromEnd = false, required this.child, required this.level, required this.wheel, required this.onZoom, required this.onTap});
  @override
  State<PageZoom> createState() => PageZoomState();
}

/// Where a page is drawn: its scale and its corner.
typedef _Place = ({double scale, Offset at});

class PageZoomState extends State<PageZoom> with SingleTickerProviderStateMixin {
  final t = TransformationController();
  late final Glide _glide;
  bool z = false;
  _Place? _to; // where a zoom under way ends

  @override
  void initState() {
    super.initState();
    _glide = Glide(this, onEnd: () {
      _to = null;
      if (mounted) widget.onZoom(z, false);
    });
    t.addListener(() {
      final n = t.value.getMaxScaleOnAxis() > 1.01;
      if (n != z) {
        setState(() => z = n);
        widget.onZoom(n, _glide.moving);
      }
    });
    _open();
  }

  @override
  void didUpdateWidget(PageZoom oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Measured, or the window changed, before anyone moved it: from its start again.
    if ((oldWidget.content != widget.content || oldWidget.view != widget.view || oldWidget.rtl != widget.rtl) && !z && _to == null && _now.at == _opened) _open();
  }

  Offset _opened = Offset.zero;

  void _open() {
    _opened = _corner(end: widget.fromEnd);
    if (_now.at != _opened) t.value = Matrix4.translationValues(_opened.dx, _opened.dy, 0);
  }

  /// How much of the page is off the screen, across and down.
  Offset get _room {
    final c = widget.content ?? widget.view;
    return Offset(math.max(0, c.width - widget.view.width), math.max(0, c.height - widget.view.height));
  }

  /// Where the page is with the start of what's read on screen, or its [end].
  Offset _corner({required bool end}) => Offset(widget.rtl == end ? 0 : -_room.dx, end ? -_room.dy : 0);

  /// More of the page than fits the screen, at its normal size.
  bool get big => !z && _room.distance > 1;

  /// Moves on to what of the page wasn't on screen yet: down, then across from the top again.
  /// False with nothing left that way.
  bool advance(int d) {
    if (!big) return false;
    final at = (_to ?? _now).at, room = _room, view = widget.view, end = _corner(end: d > 0);
    if ((end.dy - at.dy).abs() > 1) {
      _go((scale: 1, at: Offset(at.dx, (at.dy - d * view.height * .85).clamp(-room.dy, 0))));
    } else if ((end.dx - at.dx).abs() > 1) {
      final by = view.width * .85 * (end.dx < at.dx ? -1 : 1);
      _go((scale: 1, at: Offset((at.dx + by).clamp(-room.dx, 0), _corner(end: d < 0).dy)));
    } else {
      return false;
    }
    return true;
  }

  /// Moves by the wheel's [d], down the page or across one that only runs over sideways. False at its end.
  bool wheelBy(double d) {
    final at = (_to ?? _now).at, room = _room;
    final to = room.dy > 1
        ? Offset(at.dx, (at.dy - d).clamp(-room.dy, 0))
        : Offset((at.dx + (widget.rtl ? d : -d)).clamp(-room.dx, 0), at.dy);
    if ((to - at).distance < 1) return false;
    _go((scale: 1, at: to));
    return true;
  }

  @override
  void dispose() {
    if (widget.active?.page == this) widget.active!.page = null;
    _glide.dispose();
    t.dispose();
    super.dispose();
  }

  void settle() => _glide.settle();

  _Place get _now {
    final m = t.value.getTranslation();
    return (scale: t.value.getMaxScaleOnAxis(), at: Offset(m.x, m.y));
  }

  /// Zooms to [scale] with what is at [focal] kept there, inside the page's edges.
  void _zoomTo(double scale, Offset focal) {
    final view = context.size ?? Size.zero, c = widget.content ?? view;
    final end = _to ?? _now;
    final p = focal - (focal - end.at) * (scale / end.scale);
    _go((
      scale: scale,
      at: Offset(p.dx.clamp(math.min(0.0, view.width - c.width * scale), 0.0), p.dy.clamp(math.min(0.0, view.height - c.height * scale), 0.0)),
    ));
  }

  void _go(_Place to) {
    final from = _now;
    _to = to;
    _glide.run((v) {
      final s = zoomBetween(from.scale, to.scale, v);
      // Moving in step with the scale keeps the focal point still all the way.
      final at = Offset.lerp(from.at, to.at, from.scale == to.scale ? v : (s - from.scale) / (to.scale - from.scale))!;
      t.value = Matrix4.identity()
        ..translateByDouble(at.dx, at.dy, 0, 1)
        ..scaleByDouble(s, s, s, 1);
    });
  }

  /// Zooms by [k] around the middle of the screen; 0 goes back to the fit.
  void zoomBy(double k) =>
      _zoomTo(k == 0 ? 1 : ((_to ?? _now).scale * k).clamp(1.0, 8.0), (context.size ?? Size.zero).center(Offset.zero));

  @override
  Widget build(BuildContext context) {
    if (widget.active != null) widget.active!.page = this;
    return _gestures();
  }

  Widget _gestures() => GestureDetector(
        // The reader's page area speaks for it.
        excludeFromSemantics: true,
        behavior: HitTestBehavior.opaque,
        onTapUp: (d) => widget.onTap(d, () => _zoomTo(z ? 1 : widget.level, d.localPosition)),
        child: InteractiveViewer(
          transformationController: t,
          constrained: widget.content == null,
          minScale: 1,
          maxScale: 8,
          // A huge factor turns the wheel off while pinch still works.
          scaleFactor: widget.wheel ? 300 : 1e12,
          panEnabled: z || widget.content != null,
          child: widget.child,
        ),
      );
}
