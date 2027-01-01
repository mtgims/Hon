import 'dart:async';
import 'dart:io' show FileSystemException;
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/gestures.dart' show Drag;
import 'package:material_ui/material_ui.dart';

import '../core/chapter_filter.dart' show missingLabel;
import '../core/l10n.dart';
import '../core/page_trim.dart';
import '../core/reading.dart';
import '../sources/source.dart';
import 'feed.dart' show checkSourceOf, openCheckButton;
import 'kit/kit.dart';
import 'page_picture.dart';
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
    if (d == 0) return _Name(after!.label, tr('Finished: {chapter}', {'chapter': before!.label}), after.missing, fg);
    final missing = d > 0 ? edge?.link?.missing ?? const <(int, int)>[] : const <(int, int)>[];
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
      if (missing.isNotEmpty) ...[const SizedBox(height: 4), muted(missingLabel(missing))],
    ];
    final state = edge?.state;
    final Widget below;
    if (state == null) {
      below = const SizedBox.shrink();
    } else if (state == EdgeState.none) {
      below = Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(d < 0 ? tr('No previous chapter') : _ended(edge!.ending), textAlign: TextAlign.center, style: text.titleMedium?.copyWith(color: fg)),
          if (edge?.ending case Ending(upToDate: true, :final posted?)) ...[
            const SizedBox(height: 4),
            muted(tr('Last chapter: {when}', {'when': timeAgo(posted)})),
          ],
          if (edge?.ending?.silent != null) ...[
            const SizedBox(height: 10),
            FilledButton.tonal(onPressed: () => reading.retry(d), child: Text(tr('Retry'))),
          ],
        ]),
      );
    } else if (state == EdgeState.failed) {
      below = Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text('${edge!.error}', textAlign: TextAlign.center, maxLines: 3, overflow: TextOverflow.ellipsis, style: text.bodyMedium?.copyWith(color: dim)),
          const SizedBox(height: 10),
          if (checkSourceOf(edge.error) case final id?) openCheckButton(id, () => reading.retry(d)) else FilledButton.tonal(onPressed: () => reading.retry(d), child: Text(tr('Retry'))),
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

/// Why there's no chapter to read on into.
String _ended(Ending? e) => switch (e) {
      Ending(:final silent?) => tr("Couldn't check {site} for a new chapter", {'site': silent}),
      Ending(:final hidden) when hidden > 0 =>
        plural(hidden, '1 later chapter is hidden by the chapter filter', '{n} later chapters are hidden by the chapter filter'),
      Ending(upToDate: true) => tr("You're up to date"),
      _ => tr('No next chapter'),
    };

List<Shadow> _around(Color text) => [Shadow(color: (text == Colors.white ? Colors.black : Colors.white).withValues(alpha: .6), blurRadius: 16)];

class _Name extends StatelessWidget {
  final String name, under;
  final List<(int, int)> missing;
  final Color color;
  const _Name(this.name, this.under, this.missing, this.color);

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
            if (missing.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(missingLabel(missing), textAlign: TextAlign.center, style: text.bodyLarge?.copyWith(color: color.withValues(alpha: .85), shadows: shadows)),
            ],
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
  final List<(int, int)> missing; // between the chapter turned from and this one
  final Color background;
  const ChapterCue(this.chapter, {super.key, required this.beside, this.missing = const [], required this.background});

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
                if (missing.isNotEmpty) Text(missingLabel(missing), style: text.bodyLarge?.copyWith(color: color.withValues(alpha: .85), shadows: shadows)),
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
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                TitleText(chapter.label,
                    maxLines: 2, textAlign: TextAlign.center, style: text.titleMedium?.copyWith(color: Colors.white, fontWeight: FontWeight.w600)),
                if (missing.isNotEmpty) Text(missingLabel(missing), textAlign: TextAlign.center, style: text.bodyMedium?.copyWith(color: Colors.white)),
              ]),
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

  final Alignment alignment;

  /// What is left out of it, and the colors it's drawn in.
  final PageCut cut;
  final ColorFilter? colors;

  /// The box has the page's own shape; until then the picture isn't drawn in it.
  final bool ready;
  final String label;
  final Source? source;
  final void Function(ImageInfo info) onSize;
  final VoidCallback onFailed;
  final VoidCallback onRetry;

  /// Finds what to say for a file that couldn't be read.
  final Future<Object> Function(FileSystemException e)? whyUnread;

  /// Sources with the same gallery, offered when this one doesn't have it.
  final List<Source> elsewhere;
  final void Function(Source) onElsewhere;
  const ReaderPageImage(
      {super.key,
      required this.provider,
      required this.fit,
      this.alignment = Alignment.center,
      this.cut = noCut,
      this.colors,
      required this.ready,
      required this.label,
      this.source,
      required this.onSize,
      required this.onFailed,
      required this.onRetry,
      this.whyUnread,
      this.elsewhere = const [],
      required this.onElsewhere});
  @override
  State<ReaderPageImage> createState() => _ReaderPageImageState();
}

class _ReaderPageImageState extends State<ReaderPageImage> {
  ImageStream? _stream;
  ImageProvider? _asked;

  /// Of a page standing still, so it needn't be decoded again.
  ImageStreamCompleterHandle? _kept;

  /// What's drawn: the last picture that came. It stays while another size of the page is on its way.
  ImageInfo? _info;
  Object? _error;
  bool _drawn = false;
  bool _told = false;
  late final _listener = ImageStreamListener(_came, onError: (e, _) => unawaited(_failed(e)));

  void _came(ImageInfo info, bool now) {
    if (!mounted) return info.dispose();
    // At once from the cache: its build is still to come.
    void take() {
      _info?.dispose();
      _info = info;
      _error = _why = null;
    }

    now ? take() : setState(take);
    if (_told) return;
    _told = true;
    if (!now) _rest();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onSize(_info!);
    });
  }

  /// Why its file couldn't be read, once that's known.
  Object? _why;
  Future<void> _failed(Object e) async {
    if (!mounted) return;
    setState(() => _error = e);
    WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? widget.onFailed() : null);
    if (e is! FileSystemException) return;
    final why = await widget.whyUnread?.call(e);
    if (mounted) setState(() => _why = why);
  }

  /// Off while hidden, or with the system's animations off: a moving picture stands still.
  bool _moves = true;
  bool _listening = false;

  void _ask() {
    _moves = TickerMode.valuesOf(context).enabled && !(MediaQuery.maybeDisableAnimationsOf(context) ?? false);
    if (_asked != widget.provider) {
      final before = _listening ? _stream : null, kept = _kept;
      _asked = widget.provider;
      _stream = widget.provider.resolve(createLocalImageConfiguration(context));
      _told = _listening = false;
      if (!_drawn) {
        // Small, to find its borders: not to be seen.
        _info?.dispose();
        _info = null;
      }
      _kept = null;
      _listen();
      // Only now: when it's the same load, it goes on.
      _leave(before);
      kept?.dispose();
    } else if (_moves) {
      _listen();
    }
    _rest();
  }

  void _listen() {
    if (_listening) return;
    _listening = true;
    _stream!.addListener(_listener);
    _kept?.dispose();
    _kept = null;
  }

  void _rest() {
    if (_moves || !_listening || !_told) return;
    _listening = false;
    _kept = _stream!.completer?.keepAlive();
    _leave(_stream);
  }

  void _leave(ImageStream? stream) => stream
    // A load that fails once its page is gone has nobody to tell.
    ?..completer?.addEphemeralErrorListener((_, _) {})
    ..removeListener(_listener);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _ask();
  }

  @override
  void didUpdateWidget(ReaderPageImage old) {
    super.didUpdateWidget(old);
    _ask();
  }

  @override
  void dispose() {
    if (_listening) _leave(_stream);
    _kept?.dispose();
    _info?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_error case final e?) return _problem(e);
    final info = _info;
    if (info == null || !widget.ready) return _loading();
    _drawn = true;
    final cut = widget.cut;
    return PagePicture(info.image,
        fit: widget.fit, alignment: widget.alignment, part: Rect.fromLTRB(cut.left, cut.top, 1 - cut.right, 1 - cut.bottom), colors: widget.colors);
  }

  Widget _loading() => LayoutBuilder(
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
      );

  Widget _problem(Object e) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(tr('Page {page}: {error}', {'page': widget.label, 'error': _why ?? e}), textAlign: TextAlign.center, style: const TextStyle(color: Colors.white60)),
            const SizedBox(height: 8),
            Wrap(alignment: WrapAlignment.center, spacing: Gaps.min, runSpacing: Gaps.min, children: [
              if (e is SourceException && e.code == 'notFound')
                for (final s in widget.elsewhere)
                  FilledButton(onPressed: () => widget.onElsewhere(s), child: Text(tr('Open in {site}', {'site': s.name}))),
              if (checkSourceOf(e) case final id?) openCheckButton(id, widget.onRetry) else FilledButton.tonal(onPressed: widget.onRetry, child: Text(tr('Retry'))),
            ]),
          ]),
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

/// The page on screen, for the zoom keys, Next and the wheel, and its zoom, which the next page can keep.
class ZoomTarget {
  PageZoomState? page;
  double scale = 1;

  void forget() {
    page = null;
    scale = 1;
  }
}

/// Starts turning the page with the finger, which moves [by] along the way pages turn. Null where
/// there's no page that way.
typedef PullPage = Drag? Function(double by, DragStartDetails start, VoidCallback onCancel);

class PageZoom extends StatefulWidget {
  final ZoomTarget? active;
  final Widget child;
  final double level;
  final bool wheel;

  /// The page on screen is zoomed in or not, and whether it's still moving.
  final void Function(bool zoomed, bool moving) onZoom;

  /// A tap, and what a double-tap there does.
  final void Function(TapUpDetails, VoidCallback zoom) onTap;
  final Size? content; // a page bigger than the screen, moved by the zoom view; null: the screen
  final Rect? picture; // where the page's picture is in it; null: all of it
  final Size view;
  final bool rtl, vertical;

  /// Opens at the page's end: it was turned back to.
  final bool fromEnd;

  /// The zoom it opens at.
  final double opensAt;

  /// Turns the page by a swipe that starts at its edge. Also by one on a page that fits, when its
  /// first move is so long that it's taken for a pan and never gets to the page view.
  final PullPage pull;
  const PageZoom({super.key, this.active, this.content, this.picture, required this.view, this.rtl = false, this.vertical = false, this.fromEnd = false, this.opensAt = 1, required this.pull, required this.child, required this.level, required this.wheel, required this.onZoom, required this.onTap});
  @override
  State<PageZoom> createState() => PageZoomState();
}

/// Where a page is drawn: its scale and its corner.
typedef _Place = ({double scale, Offset at});

/// Where a page's corner goes along one side: with the picture's start on screen, and with its end.
typedef _Along = ({double start, double end});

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
      if (mounted && widget.active != null) widget.onZoom(z, false);
    });
    _open(widget.opensAt);
    t.addListener(() {
      final scale = t.value.getMaxScaleOnAxis(), n = scale > 1.01;
      widget.active?.scale = scale;
      if (n != z) {
        setState(() => z = n);
        if (widget.active != null) widget.onZoom(n, _glide.moving);
      }
    });
    if (widget.active != null) _shown();
  }

  @override
  void didUpdateWidget(PageZoom oldWidget) {
    super.didUpdateWidget(oldWidget);
    final untouched = _to == null && _now == _opened;
    // Measured, or the window changed, before anyone moved it: from its start again.
    if (untouched && (oldWidget.content != widget.content || oldWidget.picture != widget.picture || oldWidget.view != widget.view || oldWidget.rtl != widget.rtl)) _open(_opened.scale);
    if (widget.active != null && oldWidget.active == null) _shown();
  }

  /// Now the page on screen: whether the reader is zoomed in is up to this one.
  void _shown() {
    widget.active!.scale = _now.scale;
    WidgetsBinding.instance.addPostFrameCallback((_) => mounted && widget.active != null ? widget.onZoom(z, _glide.moving) : null);
  }

  _Place _opened = (scale: 1, at: Offset.zero);

  void _open(double scale) {
    final at = _corner(scale, end: widget.fromEnd);
    z = scale > 1.01;
    t.value = _matrix(scale, at);
    _opened = _now;
  }

  Size get _content => widget.content ?? widget.view;

  static _Along _along(double content, double from, double to, double view, double scale) {
    if ((to - from) * scale > view + 1) return (start: -from * scale, end: view - to * scale);
    final double middle = (view / 2 - (from + to) / 2 * scale).clamp(math.min(0.0, view - content * scale), 0.0);
    return (start: middle, end: middle);
  }

  Rect get _picture => widget.picture ?? Offset.zero & _content;
  _Along _across(double scale) => _along(_content.width, _picture.left, _picture.right, widget.view.width, scale);
  _Along _down(double scale) => _along(_content.height, _picture.top, _picture.bottom, widget.view.height, scale);

  /// Where the page is with the start of what's read on screen, or its [end].
  Offset _corner(double scale, {required bool end}) {
    final x = _across(scale), y = _down(scale);
    return Offset(widget.rtl == end ? x.start : x.end, end ? y.end : y.start);
  }

  /// More of the page than fits the screen.
  bool get big {
    final scale = (_to ?? _now).scale, x = _across(scale), y = _down(scale);
    return x.start - x.end > 1 || y.start - y.end > 1;
  }

  /// Moves on to what of the page wasn't on screen yet: down, then across from the top again.
  /// False with nothing left that way.
  bool advance(int d) {
    if (!big) return false;
    final (:scale, :at) = _to ?? _now;
    final x = _across(scale), y = _down(scale), view = widget.view;
    final right = (d > 0) != widget.rtl;
    if ((d > 0 ? at.dy - y.end : y.start - at.dy) > 1) {
      _go((scale: scale, at: Offset(at.dx, (at.dy - d * view.height * .85).clamp(y.end, y.start))));
    } else if ((right ? at.dx - x.end : x.start - at.dx) > 1) {
      _go((scale: scale, at: Offset((at.dx + view.width * .85 * (right ? -1 : 1)).clamp(x.end, x.start), d > 0 ? y.start : y.end)));
    } else {
      return false;
    }
    return true;
  }

  /// Moves by the wheel's [d], down the page or across one that only runs over sideways. False at its end.
  bool wheelBy(double d) {
    final (:scale, :at) = _to ?? _now;
    final x = _across(scale), y = _down(scale);
    final to = y.start - y.end > 1
        ? Offset(at.dx, (at.dy - d).clamp(y.end, y.start))
        : Offset((at.dx + (widget.rtl ? d : -d)).clamp(x.end, x.start), at.dy);
    if ((to - at).distance < 1) return false;
    _go((scale: scale, at: to));
    return true;
  }

  // --- Turning the page by a swipe that starts at its edge

  Offset? _from; // where the finger started, until it's known where it goes
  _Place? _startedAt;
  Drag? _pull;

  void _dragStart(ScaleStartDetails d) {
    _from = d.pointerCount == 1 ? d.localFocalPoint : null;
    _startedAt = _now;
  }

  void _dragMove(ScaleUpdateDetails d) {
    if (_pull case final pull?) {
      final by = widget.vertical ? Offset(0, d.focalPointDelta.dy) : Offset(d.focalPointDelta.dx, 0);
      return pull.update(DragUpdateDetails(globalPosition: d.focalPoint, delta: by, primaryDelta: by.dx + by.dy));
    }
    final from = _from;
    if (from == null) return;
    final moved = d.localFocalPoint - from;
    if (moved.distance < 4) return;
    _from = null;
    final (by, aside) = widget.vertical ? (moved.dy, moved.dx) : (moved.dx, moved.dy);
    if (d.pointerCount != 1 || by.abs() <= aside.abs() || !_edge(by)) return;
    final pull = widget.pull(by, DragStartDetails(globalPosition: d.focalPoint), () => mounted ? setState(() => _pull = null) : null);
    if (pull != null) setState(() => _pull = pull);
  }

  /// The swipe started with nothing more of the picture the way it goes.
  bool _edge(double by) {
    final (:scale, :at) = _startedAt!;
    final along = widget.vertical ? _down(scale) : _across(scale), p = widget.vertical ? at.dy : at.dx;
    return along.start - along.end <= 1 || (by < 0 ? p <= along.end + 1 : p >= along.start - 1);
  }

  void _dragEnd(ScaleEndDetails d) {
    _from = null;
    final v = d.velocity.pixelsPerSecond, along = widget.vertical ? Offset(0, v.dy) : Offset(v.dx, 0);
    _pull?.end(DragEndDetails(velocity: Velocity(pixelsPerSecond: along), primaryVelocity: along.dx + along.dy));
  }

  @override
  void dispose() {
    if (widget.active?.page == this) widget.active!.page = null;
    _glide.dispose();
    t.dispose();
    super.dispose();
  }

  void settle() => _glide.settle();
  bool get moving => _glide.moving;

  _Place get _now {
    final m = t.value.getTranslation();
    return (scale: t.value.getMaxScaleOnAxis(), at: Offset(m.x, m.y));
  }

  static Matrix4 _matrix(double scale, Offset at) => Matrix4.identity()
    ..translateByDouble(at.dx, at.dy, 0, 1)
    ..scaleByDouble(scale, scale, scale, 1);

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
      t.value = _matrix(s, at);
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
          panEnabled: _pull == null && (z || widget.content != null),
          onInteractionStart: _dragStart,
          onInteractionUpdate: _dragMove,
          onInteractionEnd: _dragEnd,
          child: widget.child,
        ),
      );
}
