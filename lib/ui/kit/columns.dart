part of 'kit.dart';

/// A column of a desktop list. Without a [width] it takes what the others leave; it's left out of
/// a list narrower than [from].
class ListColumn {
  const ListColumn(this.label, {this.width, this.from = 0, this.sort, this.up = false});
  final String label;
  final double? width;
  final double from;

  /// What a click on its name sorts by, and whether that goes from A to Z.
  final String? sort;
  final bool up;
}

/// The columns a list [width] wide has: their names above it, and each row's cells under them.
class ListColumns {
  const ListColumns(this.columns, this.width);
  final List<ListColumn> columns;
  final double width;

  static const thumb = 28.0, _gap = 16.0;

  /// A row with one line of text.
  static double height(BuildContext context) => math.max(44, measureText(context, 'Ag', Theme.of(context).textTheme.bodyMedium).height + 16);

  /// [cells] has one for each of [columns], shown or not.
  Widget row(List<Widget?> cells) {
    assert(cells.length == columns.length);
    final shown = [for (final (i, c) in columns.indexed) if (width >= c.from) (c, cells[i])];
    return Row(children: [
      const SizedBox(width: 8),
      for (final (i, (c, cell)) in shown.indexed) ...[
        if (i > 0) const SizedBox(width: _gap),
        if (c.width case final w?) SizedBox(width: w, child: cell) else Expanded(child: cell ?? const SizedBox()),
      ],
      const SizedBox(width: 8),
    ]);
  }

  Widget head(BuildContext context, {String? sort, void Function(String)? onSort}) {
    final p = Palette(context), style = Theme.of(context).textTheme.labelLarge;
    Widget name(ListColumn c) {
      final by = c.sort, on = by != null && sort == by;
      final row = Row(children: [
        Flexible(child: Text(c.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: style?.copyWith(color: on ? p.s.onSurface : p.muted))),
        if (on) Icon(c.up ? Icons.arrow_drop_up : Icons.arrow_drop_down, size: 18),
      ]);
      if (by == null || onSort == null) return SizedBox(height: 32, child: row);
      return Semantics(
        button: true,
        selected: on,
        child: InkWell(borderRadius: BorderRadius.circular(Radii.sm), onTap: () => onSort(by), child: SizedBox(height: 32, child: row)),
      );
    }

    return Material(
      type: MaterialType.transparency,
      child: Padding(padding: const EdgeInsets.fromLTRB(24, 6, 24, 0), child: row([for (final c in columns) c.label.isEmpty ? null : name(c)])),
    );
  }

  /// A row's ground and outline.
  static (Color, BorderSide) look(BuildContext context, {bool selected = false, bool picked = false, bool focused = false, bool selecting = false, bool hover = false}) {
    final p = Palette(context);
    return (
      selected || picked ? p.s.primaryContainer.withValues(alpha: .6) : p.s.onSurface.withValues(alpha: hover ? .06 : 0),
      selected || focused ? BorderSide(color: selecting && !selected ? p.s.outline : p.s.primary, width: 1.5) : BorderSide.none,
    );
  }

  /// A row's cover, in a column [width] wide.
  static Widget cover(Widget cover, {double width = thumb, required double height}) => Center(
        child: SizedBox(width: width, height: height, child: ClipRRect(borderRadius: BorderRadius.circular(Radii.xs), child: cover)),
      );

  static Widget cell(String s, TextStyle? style) => Text(s, maxLines: 1, overflow: TextOverflow.ellipsis, style: style);
}
