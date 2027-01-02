part of 'kit.dart';

/// Apple's slider in the iOS style, Material's otherwise (whose value [label] shows while dragging).
class AppSlider extends StatelessWidget {
  final double value, min, max;
  final int? divisions;
  final String? label;
  final ValueChanged<double>? onChanged, onChangeEnd;
  const AppSlider({super.key, required this.value, this.min = 0, this.max = 1, this.divisions, this.label, this.onChanged, this.onChangeEnd});

  @override
  Widget build(BuildContext context) => (iosStyle(context) ? Slider.adaptive : Slider.new)(
      value: value, min: min, max: max, divisions: divisions, label: label, onChanged: onChanged, onChangeEnd: onChangeEnd);
}

/// [label] is what screen readers call it; inside a [FieldRow] it's the row's title.
class AppSwitch extends StatelessWidget {
  final bool value;
  final ValueChanged<bool>? onChanged;
  final String? label;
  const AppSwitch({super.key, required this.value, this.onChanged, this.label});
  @override
  Widget build(BuildContext context) => MergeSemantics(
        child: Semantics(
          label: label ?? context.dependOnInheritedWidgetOfExactType<_RowTitle>()?.title,
          child: isDesktop(context)
              ? SizedBox(
                  width: 42, height: 28,
                  child: FittedBox(child: Switch(value: value, onChanged: onChanged, materialTapTargetSize: MaterialTapTargetSize.shrinkWrap)))
              : Switch.adaptive(value: value, onChanged: onChanged, activeTrackColor: Theme.of(context).colorScheme.primary),
        ),
      );
}

class _RowTitle extends InheritedWidget {
  final String title;
  const _RowTitle(this.title, {required super.child});
  @override
  bool updateShouldNotify(_RowTitle old) => old.title != title;
}

/// Marks a settings screen. There, in the Android style on a phone or tablet, sections are
/// Material 3 Expressive's grouped list: each row a tile of its own, big corners at a group's
/// ends. Desktop keeps plain sections. A screen that can be opened from elsewhere marks itself,
/// so it looks the same wherever it's opened from.
class SettingsLook extends InheritedWidget {
  const SettingsLook({super.key, required super.child});
  @override
  bool updateShouldNotify(SettingsLook old) => false;
}

bool settingsLook(BuildContext c) =>
    c.dependOnInheritedWidgetOfExactType<SettingsLook>() != null && !iosStyle(c) && !isDesktop(c);

/// Rows in a [Section] that draw their own [SettingsTile]s, such as a reorderable list.
class TiledRows extends StatelessWidget {
  final Widget child;
  const TiledRows({super.key, required this.child});
  @override
  Widget build(BuildContext context) => child;
}

class _FullCorners extends InheritedWidget {
  const _FullCorners({required super.child});
  @override
  bool updateShouldNotify(_FullCorners old) => false;
}

/// A reorderable list's `proxyDecorator` on settings screens: the row being dragged is round all
/// round, since it's no longer at either end of its group.
Widget settingsDragProxy(Widget child, int index, Animation<double> animation) => _FullCorners(child: child);

/// One row of a settings group. Corners are the tile's own shape, not a clip, and its ink follows
/// them through the [ListTileTheme] shape ([FieldRow] and [ListTile] both read it).
class SettingsTile extends StatelessWidget {
  final bool first, last, selected;
  final Widget child;
  const SettingsTile({super.key, required this.first, required this.last, this.selected = false, required this.child});

  @override
  Widget build(BuildContext context) {
    final p = Palette(context);
    final full = context.dependOnInheritedWidgetOfExactType<_FullCorners>() != null;
    const big = Radius.circular(Radii.xl), small = Radius.circular(Radii.xs);
    final shape = RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: first || full ? big : small, bottom: last || full ? big : small));
    return Padding(
      padding: EdgeInsets.only(bottom: last ? 0 : Gaps.tile),
      child: Material(
        color: selected ? p.s.primaryContainer : p.card,
        shape: shape,
        child: ListTileTheme.merge(shape: shape, child: child),
      ),
    );
  }
}

/// A row's icon on settings screens: in a neutral circle.
Widget settingsIcon(BuildContext context, IconData icon) {
  final s = Theme.of(context).colorScheme;
  return Container(
    width: 40,
    height: 40,
    decoration: BoxDecoration(color: s.surfaceContainerHighest, shape: BoxShape.circle),
    child: Icon(icon, size: 22, color: s.onSurface),
  );
}

class Section extends StatelessWidget {
  final String? title, help;
  final Widget? trailing;
  final List<Widget> children;
  final EdgeInsets margin;
  const Section({super.key, this.title, this.help, this.trailing, required this.children, this.margin = const EdgeInsets.only(bottom: 24)});

  @override
  Widget build(BuildContext context) {
    if (settingsLook(context)) return _tiled(context);
    final p = Palette(context), text = Theme.of(context).textTheme, ios = iosStyle(context);
    // iOS: plain grey heading in line with the rows' text.
    final side = ios ? 16.0 : 4.0;
    return Padding(
      padding: margin,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (title != null) SectionTitle(title!, trailing: trailing),
        if (help != null)
          Padding(padding: EdgeInsets.fromLTRB(side, 0, 4, 8), child: Text(help!, style: text.bodySmall?.copyWith(color: p.muted))),
        Material(
          color: p.card,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(sectionRadius(context)), side: p.side),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (final (i, c) in children.indexed) ...[
              if (i > 0) rowSeparator(context, c),
              c,
            ],
          ]),
        ),
      ]),
    );
  }
}

extension on Section {
  Widget _tiled(BuildContext context) {
    final p = Palette(context), text = Theme.of(context).textTheme;
    return Padding(
      padding: margin,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (title != null) SectionTitle(title!, trailing: trailing),
        if (help != null) Padding(padding: const EdgeInsets.fromLTRB(16, 0, 4, 10), child: Text(help!, style: text.bodySmall?.copyWith(color: p.muted))),
        for (final (i, c) in children.indexed)
          switch (c) {
            TiledRows() when i == children.length - 1 => c,
            TiledRows() => Padding(padding: const EdgeInsets.only(bottom: Gaps.tile), child: c),
            _ => SettingsTile(first: i == 0, last: i == children.length - 1, child: c),
          },
      ]),
    );
  }
}

/// A [Section]'s title, with [trailing] at its end.
class SectionTitle extends StatelessWidget {
  final String title;
  final Widget? trailing;
  const SectionTitle(this.title, {super.key, this.trailing});

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), text = Theme.of(context).textTheme, ios = iosStyle(context);
    if (settingsLook(context)) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 4, 10),
        child: Row(children: [
          Expanded(child: Text(title, style: text.titleSmall?.copyWith(color: p.s.primary, fontWeight: FontWeight.w600))),
          ?trailing,
        ]),
      );
    }
    // iOS: plain grey heading in line with the rows' text.
    return Padding(
      padding: EdgeInsets.fromLTRB(ios ? 16 : 4, 0, ios ? 8 : 4, ios ? 6 : 8),
      child: Row(children: [
        Expanded(
            child: Text(title,
                style: ios ? text.bodyMedium?.copyWith(color: p.muted, fontWeight: FontWeight.w500) : text.titleSmall?.copyWith(fontWeight: FontWeight.w700))),
        ?trailing,
      ]),
    );
  }
}

/// A [Section] for a [SectionList], whose rows are built as they're scrolled to: for sections of
/// hundreds of rows. [row] builds the row at an index below [rows].
class LazySection {
  final String? title;
  final Widget? trailing;
  final int rows;
  final Widget Function(BuildContext context, int i) row;
  const LazySection({this.title, this.trailing, required this.rows, required this.row});

  int get _length => rows == 0 ? 0 : (title == null ? 0 : 1) + rows;

  Widget _part(BuildContext context, int i) {
    if (title != null && i-- == 0) return SectionTitle(title!, trailing: trailing);
    final last = i == rows - 1;
    return Padding(
      padding: EdgeInsets.only(bottom: last ? 24 : 0),
      child: SectionRow(first: i == 0, last: last, child: row(context, i)),
    );
  }
}

/// A scrolling column of [parts], each a widget or a [LazySection], that builds only what is on
/// screen. At most [maxWidth] wide, placed as [columnAlign] says.
class SectionList extends StatelessWidget {
  final List<Object> parts;
  final EdgeInsets padding;
  final double maxWidth;
  final Alignment? align;
  const SectionList({super.key, required this.parts, this.padding = EdgeInsets.zero, this.maxWidth = double.infinity, this.align});

  @override
  Widget build(BuildContext context) => WidthBuilder(builder: (context, width) {
        final room = math.max(0.0, width - padding.horizontal - maxWidth);
        final left = switch (align ?? columnAlign(context)) { Alignment(x: < 0) => 0.0, Alignment(x: > 0) => room, _ => room / 2 };
        final starts = <int>[];
        var n = 0;
        for (final part in parts) {
          starts.add(n);
          n += part is LazySection ? part._length : 1;
        }
        return ListView.builder(
          padding: padding.copyWith(left: padding.left + left, right: padding.right + room - left),
          itemCount: n,
          itemBuilder: (context, i) {
            var k = starts.length - 1;
            while (starts[k] > i) {
              k--;
            }
            return switch (parts[k]) { final LazySection s => s._part(context, i - starts[k]), final Widget w => w, _ => const SizedBox() };
          },
        );
      });
}

double sectionRadius(BuildContext context) => iosStyle(context) ? Radii.group : Radii.md;

/// The line above [row] in a section. iOS: a hairline from where the row's text starts, past
/// its icon, as Apple's grouped lists.
Widget rowSeparator(BuildContext context, Widget row) {
  final p = Palette(context);
  if (!iosStyle(context)) return Divider(height: 1, thickness: 1, color: p.border.withValues(alpha: .6));
  final start = switch (row) {
    FieldRow() => row.textStart,
    // The tile's own spacing: 16 padding, its leading's least width, then the gap.
    ListTile(leading: _?) => 16.0 +
        (row.minLeadingWidth ?? ListTileTheme.of(context).minLeadingWidth ?? (Theme.of(context).useMaterial3 ? 24 : 40)) +
        (row.horizontalTitleGap ?? ListTileTheme.of(context).horizontalTitleGap ?? 16),
    _ => 16.0,
  };
  return Divider(height: 1, thickness: .5, indent: start, color: p.border);
}

/// Rows under it are drawn on the page itself, not on a card.
class PlainRows extends InheritedWidget {
  const PlainRows({super.key, this.short = false, required super.child});

  /// In a narrow column: only what matters most beside each row's name.
  final bool short;
  static bool of(BuildContext c) => c.dependOnInheritedWidgetOfExactType<PlainRows>() != null;
  static bool shortOf(BuildContext c) => c.dependOnInheritedWidgetOfExactType<PlainRows>()?.short ?? false;
  @override
  bool updateShouldNotify(PlainRows old) => old.short != short;
}

/// One row of a [Section] card, for sections built row by row in a sliver list.
class SectionRow extends StatelessWidget {
  final bool first, last;
  final Widget child;
  
  /// Goes by too fast to be used: it only looks the same.
  final bool light;
  const SectionRow({super.key, required this.first, required this.last, this.light = false, required this.child});

  @override
  Widget build(BuildContext context) {
    if (PlainRows.of(context)) return light ? child : Material(type: MaterialType.transparency, child: child);
    if (settingsLook(context)) return SettingsTile(first: first, last: last, child: child);
    final p = Palette(context), round = sectionRadius(context);
    if (light && !first && !last) {
      return DecoratedBox(
        decoration: BoxDecoration(color: p.card, border: Border(left: p.side, right: p.side)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [rowSeparator(context, child), child]),
      );
    }
    final r = Radius.circular(round);
    final radius = BorderRadius.vertical(top: first ? r : Radius.zero, bottom: last ? r : Radius.zero);
    return ClipRect(
      child: Stack(children: [
        // This row's slice of the card outline.
        Positioned(
          left: 0,
          right: 0,
          top: first ? 0 : -round,
          bottom: last ? 0 : -round,
          child: DecoratedBox(
              decoration: ShapeDecoration(color: p.card, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(round), side: p.side))),
        ),
        ClipRRect(
          borderRadius: radius,
          child: Material(
            type: MaterialType.transparency,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (!first) rowSeparator(context, child),
              child,
            ]),
          ),
        ),
      ]),
    );
  }
}

/// Label and help on the left, control on the right (below when narrow).
class FieldRow extends StatelessWidget {
  final String title, help;
  final Widget control;
  final VoidCallback? onTap;
  final bool wide; // control fills a fixed column
  final bool small; // control always stays beside the label
  final Widget? leading;
  final VoidCallback? onLongPress;
  final GestureTapUpCallback? onSecondaryTapUp;

  /// What sets a [wide] control back, null when there's nothing to: before the control, or at the
  /// end of the title when that's over it. Its room is always there.
  final (Widget?,)? reset;

  /// One of a list of choices, and whether it's the chosen one.
  final bool? selected;
  final int? helpLines; // cut with … after these
  /// How wide [leading] is, when it isn't an [Icon] or [SizedBox] that says so.
  final double? leadingWidth;
  const FieldRow(
      {super.key,
      required this.title,
      this.help = '',
      required this.control,
      this.onTap,
      this.wide = false,
      this.reset,
      this.small = false,
      this.leading,
      this.onLongPress,
      this.onSecondaryTapUp,
      this.selected,
      this.helpLines,
      this.leadingWidth});

  /// Where the title starts, for the separator above the row.
  double get textStart {
    final l = leading;
    if (l == null) return 16;
    final w = leadingWidth ?? switch (l) { Icon(:final size) => size ?? 24, SizedBox(:final width) => width ?? 24, _ => 24 };
    return 16 + w + 12;
  }

  @override
  Widget build(BuildContext context) {
    Widget label = Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      Text(title, style: RowText.title(context)),
      if (help.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 2), child: Text(help, maxLines: helpLines, overflow: helpLines == null ? null : TextOverflow.ellipsis, style: RowText.help(context))),
    ]);
    final tiled = settingsLook(context);
    if (leading case final l?) {
      label = Row(children: [
        if (tiled && l is Icon && l.icon != null) settingsIcon(context, l.icon!) else l,
        SizedBox(width: tiled ? 16 : 12),
        Flexible(child: label),
      ]);
    }
    final tappable = onTap != null || onLongPress != null;
    // A row you can tap is read out by its title, and its own buttons stay apart.
    if (tappable) label = ExcludeSemantics(child: label);
    Widget row = InkWell(
      customBorder: tiled ? ListTileTheme.of(context).shape : null,
      onTap: onTap,
      onLongPress: onLongPress,
      onSecondaryTapUp: onSecondaryTapUp,
      child: Container(
        // A finger's width on touch.
        constraints: BoxConstraints(minHeight: isDesktop(context) ? 0 : 48),
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: LayoutBuilder(
          builder: (_, box) => !small && box.maxWidth < 560
              ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  if (reset case (final undo,)?)
                    Row(children: [Expanded(child: label), SizedBox.square(dimension: 28, child: undo)])
                  else
                    label,
                  const SizedBox(height: 6),
                  wide ? control : Align(alignment: Alignment.centerRight, child: control),
                ])
              : wide
                  ? Row(children: [Expanded(child: label), const SizedBox(width: 16), SizedBox(width: 300, child: switch (reset) {
                      (final undo,) => Row(children: [SizedBox(width: 34, child: undo), Expanded(child: control)]),
                      null => control,
                    })])
                  : KeepWords(
                      main: label,
                      need: widestWord(context, title, RowText.title(context)) + (leading == null ? 0 : tiled ? 56 : textStart - 16),
                      side: Padding(padding: const EdgeInsetsDirectional.only(start: 16), child: control)),
        ),
      ),
    );
    if (tappable) row = Semantics(container: true, button: onTap != null, selected: selected, label: title, hint: help.isEmpty ? null : help, child: row);
    return _RowTitle(title, child: row);
  }
}
