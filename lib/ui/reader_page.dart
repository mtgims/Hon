import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../core/l10n.dart';
import '../core/reading.dart';
import '../sources/source.dart';
import 'kit/kit.dart';
import 'tokens.dart';
import 'widgets.dart';

/// Between two chapters in the reader, or past the first or last one: what was finished, what
/// comes next, and how that one is coming along.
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
    final other = d == 0 ? null : edge?.link?.label;
    Widget muted(String t) => Text(t, textAlign: TextAlign.center, style: text.bodyMedium?.copyWith(color: dim));
    final title = switch (d) {
      0 => tr('Next: {chapter}', {'chapter': after!.label}),
      < 0 => after!.label,
      _ => other != null && reading.runsOn ? tr('Next: {chapter}', {'chapter': other}) : null,
    };
    final lines = <Widget>[
      if (before != null) muted(tr('Finished: {chapter}', {'chapter': before.label})),
      if (d < 0 && other != null && reading.runsOn) muted(tr('Previous: {chapter}', {'chapter': other})),
      if (title != null) ...[
        if (before != null || d < 0 && other != null && reading.runsOn) const SizedBox(height: 6),
        Text(title, textAlign: TextAlign.center, style: text.titleMedium?.copyWith(color: fg, fontWeight: FontWeight.w600)),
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

class ReaderPageImage extends StatefulWidget {
  final ImageProvider provider;
  final BoxFit fit;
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
        frameBuilder: (_, child, frame, sync) => (_drawn |= frame != null || sync)
            ? child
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

/// How long a tap waits to become a double-tap.
const doubleTapWindow = Duration(milliseconds: 260);

/// Which page's zoom view the zoom keys move: the one on screen.
class ZoomTarget {
  PageZoomState? page;
}

class PageZoom extends StatefulWidget {
  final ZoomTarget? active;
  final Widget child;
  final double level;
  final bool wheel;
  final void Function(bool) onZoom;
  final void Function(TapUpDetails) onTap;
  final bool Function(Offset)? fast; // where a double click zooms, given a global position
  final bool wait; // hold taps there until they can't become one
  final Size? content; // a page bigger than the screen, moved by the zoom view; null: the screen
  const PageZoom({super.key, this.active, this.fast, this.wait = false, this.content, required this.child, required this.level, required this.wheel, required this.onZoom, required this.onTap});
  @override
  State<PageZoom> createState() => PageZoomState();
}

class PageZoomState extends State<PageZoom> {
  final t = TransformationController();
  Offset at = Offset.zero;
  bool z = false;

  @override
  void initState() {
    super.initState();
    t.addListener(() {
      final n = t.value.getMaxScaleOnAxis() > 1.01;
      if (n != z) {
        setState(() => z = n);
        widget.onZoom(n);
      }
    });
  }

  @override
  void dispose() {
    if (widget.active?.page == this) widget.active!.page = null;
    pending?.cancel();
    t.dispose();
    super.dispose();
  }

  /// Zooms by [k] around the middle of the screen, kept inside the page; 0 goes back to the fit.
  void zoomBy(double k) {
    final view = context.size ?? Size.zero, c = widget.content ?? view, mid = view.center(Offset.zero);
    final s = t.value.getMaxScaleOnAxis(), n = k == 0 ? 1.0 : (s * k).clamp(1.0, 8.0);
    final p = t.toScene(mid);
    t.value = Matrix4.identity()
      ..translateByDouble((mid.dx - p.dx * n).clamp(math.min(0.0, view.width - c.width * n), 0.0),
          (mid.dy - p.dy * n).clamp(math.min(0.0, view.height - c.height * n), 0.0), 0, 1)
      ..scaleByDouble(n, n, n, 1);
  }

  DateTime lastTap = DateTime(0);
  Timer? pending;

  void _fastTap(TapUpDetails d) {
    if (widget.wait) {
      final waits = widget.level > 1 && (z || widget.fast!(d.globalPosition));
      final twice = waits && (pending?.isActive ?? false) && (d.localPosition - at).distance < kDoubleTapSlop;
      at = d.localPosition;
      pending?.cancel();
      if (twice) return _double();
      if (!waits) return widget.onTap(d);
      pending = Timer(doubleTapWindow, () => mounted ? widget.onTap(d) : null);
      return;
    }
    final now = DateTime.now();
    final twice = widget.level > 1 &&
        widget.fast!(d.globalPosition) &&
        now.difference(lastTap) < kDoubleTapTimeout &&
        (d.localPosition - at).distance < kDoubleTapSlop;
    lastTap = twice ? DateTime(0) : now;
    at = d.localPosition;
    if (twice) _double();
    widget.onTap(d); // the second toggle puts the bars back
  }

  void _double() {
    final view = context.size ?? Size.zero, c = widget.content ?? view;
    final p = t.toScene(at);
    if (z) {
      // Back to scale 1 with the same spot under the finger, kept inside the page.
      t.value = Matrix4.translationValues(
          (at.dx - p.dx).clamp(math.min(0.0, view.width - c.width), 0.0), (at.dy - p.dy).clamp(math.min(0.0, view.height - c.height), 0.0), 0);
      return;
    }
    final l = widget.level;
    t.value = Matrix4.identity()
      ..translateByDouble(at.dx - p.dx * l, at.dy - p.dy * l, 0, 1)
      ..scaleByDouble(l, l, l, 1);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.active != null) widget.active!.page = this;
    return _gestures();
  }

  Widget _gestures() => GestureDetector(
        // The reader's page area speaks for it.
        excludeFromSemantics: true,
        behavior: HitTestBehavior.opaque,
        onTapUp: widget.fast != null ? _fastTap : widget.onTap,
        onDoubleTapDown: widget.level > 1 && widget.fast == null ? (d) => at = d.localPosition : null,
        onDoubleTap: widget.level > 1 && widget.fast == null ? _double : null,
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
