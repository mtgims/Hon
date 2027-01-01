import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../core/l10n.dart';
import '../core/chapter_lists.dart';
import 'kit/kit.dart';
import 'tokens.dart';

/// How many chapters a list has before it can be jumped in.
const _long = 100;

final _marks = Expando<List<(int, int)>>();

/// The hundreds [list] has chapters of, in its order: each with where its first chapter is.
List<(int, int)> chapterMarks(List<ChapterEntry> list) => _marks[list] ??= _marksOf(list);

List<(int, int)> _marksOf(List<ChapterEntry> list) {
  if (list.length < _long) return const [];
  final lowest = <int, (double, int)>{};
  for (final (i, e) in list.indexed) {
    final n = e.chapter.number;
    if (n == null || n < 100 || !n.isFinite) continue;
    final hundred = n ~/ 100 * 100, best = lowest[hundred];
    if (best == null || n < best.$1) lowest[hundred] = (n, i);
  }
  return [for (final e in lowest.entries) (e.key, e.value.$2)]..sort((a, b) => a.$2.compareTo(b.$2));
}

TextStyle? _style(BuildContext context) => Theme.of(context).textTheme.labelLarge;

/// Places to jump to in a long list of chapters, on a line that stays over its rows as they scroll.
class ChapterJumps extends StatefulWidget {
  const ChapterJumps({super.key, required this.stopped, required this.marks, required this.rowHeight, required this.rowOf});

  /// Where the chapter the user stopped at is; null when none was begun.
  final int? stopped;
  final List<(int, int)> marks;

  /// Of every row, when they're all as tall.
  final double? rowHeight;

  /// The row a chapter is on.
  final int Function(int chapter) rowOf;

  static double _line(BuildContext context) => math.max(isDesktop(context) ? 32 : 48, _word(context) + 8);
  static double _word(BuildContext context) => measureText(context, '0', _style(context)).height;

  /// Keeps the words clear of the [TopFade] over a list on the page itself.
  static double _above(BuildContext context) => PlainRows.of(context) ? math.max(0, TopFade.height - (_line(context) - _word(context)) / 2) : 0;

  static double heightOf(BuildContext context) => _above(context) + _line(context);

  @override
  State<ChapterJumps> createState() => _ChapterJumpsState();
}

class _ChapterJumpsState extends State<ChapterJumps> {
  static const _arrow = 32.0;
  final _along = ScrollController();

  /// More places than there's room for.
  var _more = false;

  @override
  void dispose() {
    _along.dispose();
    super.dispose();
  }

  bool _measured(ScrollMetricsNotification n) {
    final arrows = _more && isDesktop(context) ? 2 * _arrow : 0;
    final more = n.metrics.maxScrollExtent > arrows;
    if (more != _more) setState(() => _more = more);
    return false;
  }

  void _slide(double by) {
    final at = _along.position, to = (at.pixels + by).clamp(0.0, at.maxScrollExtent);
    unawaited(Motion.scroll(_along, to));
  }

  void _wheel(PointerSignalEvent e) {
    if (e is! PointerScrollEvent || !_more || e.scrollDelta.dy == 0) return;
    GestureBinding.instance.pointerSignalResolver.register(e, (_) {
      final at = _along.position;
      _along.jumpTo((at.pixels + e.scrollDelta.dy).clamp(0.0, at.maxScrollExtent));
    });
  }

  @override
  Widget build(BuildContext context) {
    final color = Palette(context).muted, desktop = isDesktop(context), least = desktop ? 32.0 : 48.0;
    Widget place(String name, String? says, VoidCallback go) => Semantics(
          button: true,
          label: says,
          excludeSemantics: says != null,
          onTap: says == null ? null : go,
          child: InkWell(
            borderRadius: BorderRadius.circular(Radii.sm),
            onTap: go,
            child: Container(
              constraints: BoxConstraints(minWidth: least),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(name, style: _style(context)?.copyWith(color: color)),
            ),
          ),
        );
    Widget arrow(IconData icon, String name, int way) => ListenableBuilder(
          listenable: _along,
          builder: (context, _) {
            final at = _along.hasClients && _along.position.hasContentDimensions ? _along.position : null;
            final end = at == null || (way < 0 ? at.pixels <= 0 : at.pixels >= at.maxScrollExtent);
            return IconButton(
              tooltip: name,
              style: IconButton.styleFrom(fixedSize: const Size.square(_arrow), minimumSize: Size.zero, padding: EdgeInsets.zero, tapTargetSize: MaterialTapTargetSize.shrinkWrap),
              icon: Icon(icon, size: 20),
              onPressed: end ? null : () => _slide(way * at.viewportDimension * .8),
            );
          },
        );
    return Material(
      type: MaterialType.transparency,
      child: Container(
        height: ChapterJumps.heightOf(context),
        padding: EdgeInsets.only(top: ChapterJumps._above(context)),
        child: Row(children: [
          place(tr('Top'), tr('Go to the top'), _toTop),
          if (desktop && _more) arrow(Icons.chevron_left, tr('Scroll left'), -1),
          Expanded(
            // The same one as the arrows come and go.
            key: const ValueKey('places'),
            child: Listener(
              onPointerSignal: _wheel,
              child: NotificationListener<ScrollMetricsNotification>(
                onNotification: _measured,
                child: ScrollConfiguration(
                  behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false, dragDevices: PointerDeviceKind.values.toSet()),
                  child: SingleChildScrollView(controller: _along, scrollDirection: Axis.horizontal, primary: false, child: Row(children: [
                    if (widget.stopped case final at?) place(tr('Where you stopped'), null, () => _jump(at)),
                    for (final (hundred, at) in widget.marks) place('$hundred', tr('Go to chapter {n}', {'n': hundred}), () => _jump(at)),
                  ])),
                ),
              ),
            ),
          ),
          if (desktop && _more) arrow(Icons.chevron_right, tr('Scroll right'), 1),
        ]),
      ),
    );
  }

  _RenderUnderJumps get _rows {
    final group = context.findAncestorRenderObjectOfType<RenderSliverMainAxisGroup>()!;
    var rows = group.firstChild;
    while (rows is! _RenderUnderJumps) {
      rows = group.childAfter(rows!);
    }
    return rows;
  }

  double _startOf(int row, _RenderUnderJumps rows) => switch (widget.rowHeight) { final height? => row * height, null => (rows.child! as _RenderJumpRows).startAt(row) };

  void _toTop() {
    _startOf(0, _rows);
    Scrollable.of(context, axis: Axis.vertical).position.jumpTo(0);
  }

  /// Puts [chapter] right under this line, without building the rows on the way.
  void _jump(int chapter) {
    final rows = _rows, at = _startOf(widget.rowOf(chapter), rows), scroll = Scrollable.of(context, axis: Axis.vertical).position;
    RenderObject top = rows;
    while (top.parent is! RenderViewport) {
      top = top.parent!;
    }
    final view = top.parent! as RenderViewport;
    var pinned = ChapterJumps.heightOf(context);
    for (var s = view.childBefore(top as RenderSliver); s != null; s = view.childBefore(s)) {
      pinned += s.geometry!.maxScrollObstructionExtent;
    }
    final to = rows.constraints.precedingScrollExtent + at - pinned;
    scroll.jumpTo(to.clamp(0, math.max(0, scroll.maxScrollExtent)));
    // How long the list is was a guess until its last rows were built.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (scroll.hasPixels && scroll.pixels > scroll.maxScrollExtent) scroll.jumpTo(scroll.maxScrollExtent);
    });
  }
}

/// The rows [ChapterJumps] stays over: drawn and tapped only below it, as it has the page behind it.
class UnderJumps extends SingleChildRenderObjectWidget {
  const UnderJumps({super.key, required Widget sliver}) : super(child: sliver);

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderUnderJumps();
}

class _RenderUnderJumps extends RenderProxySliver {
  final _clip = LayerHandle<ClipRectLayer>();

  Rect get _below => Rect.fromLTRB(0, math.min(constraints.overlap, geometry!.paintExtent), constraints.crossAxisExtent, geometry!.paintExtent);

  @override
  void paint(PaintingContext context, Offset offset) {
    if (constraints.overlap <= 0) {
      _clip.layer = null;
      return super.paint(context, offset);
    }
    _clip.layer = context.pushClipRect(needsCompositing, offset, _below, super.paint, oldLayer: _clip.layer);
  }

  @override
  Rect? describeApproximatePaintClip(RenderObject child) => constraints.overlap > 0 ? _below : null;

  @override
  bool hitTestChildren(SliverHitTestResult result, {required double mainAxisPosition, required double crossAxisPosition}) =>
      mainAxisPosition >= constraints.overlap && super.hitTestChildren(result, mainAxisPosition: mainAxisPosition, crossAxisPosition: crossAxisPosition);

  @override
  void dispose() {
    _clip.layer = null;
    super.dispose();
  }
}

/// A list of rows of any height that can start over at one far away.
class JumpRows extends SliverMultiBoxAdaptorWidget {
  JumpRows({super.key, required int count, required NullableIndexedWidgetBuilder builder}) : super(delegate: SliverChildBuilderDelegate(builder, childCount: count));

  @override
  RenderSliverMultiBoxAdaptor createRenderObject(BuildContext context) => _RenderJumpRows(childManager: context as SliverMultiBoxAdaptorElement);
}

class _RenderJumpRows extends RenderSliverList {
  _RenderJumpRows({required super.childManager});

  (int, double)? _start;

  /// Where the row [index] is. One not built starts the list over there, at a guess of how tall the
  /// rows before it are; [RenderSliverList] puts that right as they're scrolled to.
  double startAt(int index) {
    final first = firstChild, last = lastChild;
    if (first == null || last == null) return 0;
    for (RenderBox? c = first; c != null; c = childAfter(c)) {
      if (indexOf(c) == index) return childScrollOffset(c)!;
    }
    final from = indexOf(first), begin = childScrollOffset(first)!;
    final each = (childScrollOffset(last)! + paintExtentOf(last) - begin) / (indexOf(last) - from + 1);
    final at = index == 0 ? 0.0 : math.max(0.0, begin + (index - from) * each);
    _start = (index, at);
    markNeedsLayout();
    return at;
  }

  @override
  void performLayout() {
    if (_start != null && firstChild != null) collectGarbage(childCount, 0);
    super.performLayout();
  }

  @override
  bool addInitialChild({int index = 0, double layoutOffset = 0.0}) {
    final start = _start;
    _start = null;
    if (start != null && super.addInitialChild(index: start.$1, layoutOffset: start.$2)) return true;
    return super.addInitialChild(index: index, layoutOffset: layoutOffset);
  }
}
