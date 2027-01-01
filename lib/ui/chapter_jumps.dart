import 'dart:math' as math;
import 'dart:ui' show PointerDeviceKind;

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

/// Places to jump to in a long list of chapters, on one line of its header.
class ChapterJumps extends StatelessWidget {
  const ChapterJumps({super.key, required this.stopped, required this.marks, required this.rowHeight, required this.rowOf});

  /// Where the chapter the user stopped at is; null when none was begun.
  final int? stopped;
  final List<(int, int)> marks;

  /// Of every row, when they're all as tall.
  final double? rowHeight;

  /// The row a chapter is on.
  final int Function(int chapter) rowOf;

  static double heightOf(BuildContext context) => math.max(isDesktop(context) ? 32 : 48, measureText(context, '0', _style(context)).height + 8);

  @override
  Widget build(BuildContext context) {
    final color = Palette(context).muted, least = isDesktop(context) ? 32.0 : 48.0;
    Widget place(String name, String? says, int chapter) => Semantics(
          button: true,
          label: says,
          excludeSemantics: says != null,
          onTap: says == null ? null : () => _jump(context, chapter),
          child: InkWell(
            borderRadius: BorderRadius.circular(Radii.sm),
            onTap: () => _jump(context, chapter),
            child: Container(
              constraints: BoxConstraints(minWidth: least),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(name, style: _style(context)?.copyWith(color: color)),
            ),
          ),
        );
    return SizedBox(
      height: heightOf(context),
      child: ScrollConfiguration(
        // A mouse has no other way along it.
        behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false, dragDevices: PointerDeviceKind.values.toSet()),
        child: ListView(scrollDirection: Axis.horizontal, primary: false, padding: EdgeInsets.zero, children: [
          if (stopped case final at?) place(tr('Where you stopped'), null, at),
          for (final (hundred, at) in marks) place('$hundred', tr('Go to chapter {n}', {'n': hundred}), at),
        ]),
      ),
    );
  }

  /// Puts [chapter] near the top, clear of what's pinned there, without building the rows on the way.
  void _jump(BuildContext context, int chapter) {
    final row = rowOf(chapter), scroll = Scrollable.of(context, axis: Axis.vertical).position;
    final RenderSliver list;
    final double at;
    if (rowHeight case final height?) {
      list = context.findAncestorRenderObjectOfType<RenderSliverToBoxAdapter>()!;
      at = list.geometry!.scrollExtent + row * height;
    } else {
      final rows = context.findAncestorRenderObjectOfType<_RenderJumpRows>()!;
      list = rows;
      at = rows.startAt(row + 1);
    }
    RenderObject top = list;
    while (top.parent is! RenderViewport) {
      top = top.parent!;
    }
    final view = top.parent! as RenderViewport;
    var pinned = 0.0;
    for (var s = view.childBefore(top as RenderSliver); s != null; s = view.childBefore(s)) {
      pinned += s.geometry!.maxScrollObstructionExtent;
    }
    final to = list.constraints.precedingScrollExtent + at - pinned - 48;
    scroll.jumpTo(to.clamp(0, math.max(0, scroll.maxScrollExtent)));
    // How long the list is was a guess until its last rows were built.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (scroll.hasPixels && scroll.pixels > scroll.maxScrollExtent) scroll.jumpTo(scroll.maxScrollExtent);
    });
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
    final at = math.max(0.0, begin + (index - from) * each);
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
