part of 'kit.dart';

class MenuAct {
  final IconData? icon;
  final String label, hint;
  final VoidCallback? run;
  final bool divider, danger, header, checked;

  /// Touch: shown as a button at the top of the sheet, named [short] there when given.
  final bool quick;
  final String? short;
  const MenuAct(this.label, this.run, {this.icon, this.hint = '', this.danger = false, this.checked = false, this.quick = false, this.short})
      : divider = false,
        header = false;
  const MenuAct.divider()
      : label = '', run = null, icon = null, hint = '', divider = true, danger = false, header = false, checked = false, quick = false, short = null;
  const MenuAct.header(this.label)
      : run = null, icon = null, hint = '', divider = false, danger = false, header = true, checked = false, quick = false, short = null;
}

List<PopupMenuEntry<MenuAct>> _entries(BuildContext context, List<MenuAct> items) {
  final p = Palette(context), text = Theme.of(context).textTheme;
  return [
    for (final i in items)
      if (i.divider)
        const PopupMenuDivider(height: 9)
      else if (i.header)
        PopupMenuItem(
          enabled: false,
          height: 30,
          child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 300),
              child: Text(i.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.labelMedium?.copyWith(color: p.muted, fontWeight: FontWeight.w700))),
        )
      else
        PopupMenuItem(
          value: i,
          enabled: i.run != null,
          height: 36,
          child: Row(children: [
            SizedBox(
                width: 28,
                child: i.checked
                    ? const Icon(Icons.check, size: 18)
                    : i.icon == null
                        ? null
                        : Icon(i.icon, size: 18, color: i.danger ? p.s.error : p.muted)),
            Flexible(
                child: Text(i.label, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: text.bodyMedium?.copyWith(color: i.run == null ? p.muted : i.danger ? p.s.error : null))),
            if (i.hint.isNotEmpty) ...[const SizedBox(width: 24), Text(i.hint, style: text.bodySmall?.copyWith(color: p.muted))],
          ]),
        ),
  ];
}

void haptic() {
  if (app.settings.b('ui.haptics')) HapticFeedback.mediumImpact();
}

/// Context menu at the pointer on desktop, bottom sheet on touch. [top] goes above the
/// sheet's first header.
/// Tests see every menu as it opens (the UI audit checks their wording).
@visibleForTesting
void Function(List<MenuAct> items)? debugMenuShown;

Future<void> showActions(BuildContext context, List<MenuAct> items, {Offset? at, Widget? top}) async {
  debugMenuShown?.call(items);
  if (isDesktop(context)) {
    final overlay = Overlay.of(context, rootOverlay: true).context.findRenderObject() as RenderBox;
    final Offset pos;
    if (at != null) {
      pos = at;
    } else {
      final b = context.findRenderObject() as RenderBox;
      pos = b.localToGlobal(Offset(0, b.size.height));
    }
    final a = await showMenu<MenuAct>(
      popUpAnimationStyle: AnimationStyle.noAnimation,
      context: context,
      useRootNavigator: true,
      position: RelativeRect.fromRect(pos & Size.zero, Offset.zero & overlay.size),
      constraints: const BoxConstraints(minWidth: 220, maxWidth: 380),
      items: _entries(context, items),
    );
    a?.run?.call();
    return;
  }
  final quick = [for (final i in items) if (i.quick) i];
  var rows = [for (final i in items) if (!i.quick) i];
  if (top != null && rows.firstOrNull?.header == true) rows = rows.sublist(1);
  while (rows.firstOrNull?.divider == true) {
    rows = rows.sublist(1);
  }
  // Tablets and iOS style get a popover next to what was touched.
  if (isTablet(context) || iosStyle(context)) {
    final a = await _popover(context, at, top, quick, rows);
    a?.run?.call();
    return;
  }
  final a = await showModalBottomSheet<MenuAct>(
    sheetAnimationStyle: Motion.popup,
    context: context,
    useRootNavigator: true,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    constraints: const BoxConstraints(maxWidth: 560),
    builder: (c) {
      final p = Palette(c), text = Theme.of(c).textTheme;
      return SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * .78),
          // A primary list takes every drag, so the sheet could only be closed by its handle.
          child: ListView(primary: false, shrinkWrap: true, padding: const EdgeInsets.only(bottom: 8), children: [
            if (top != null) Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 12), child: top),
            if (quick.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                // Equal tiles even when a label takes two lines.
                child: IntrinsicHeight(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  for (final q in quick)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Material(
                          color: p.s.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(Radii.lg),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: q.run == null ? null : () => Navigator.pop(c, q),
                            child: Opacity(
                              opacity: q.run == null ? .4 : 1,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 2),
                                child: Column(children: [
                                  Icon(q.icon, color: p.s.primary),
                                  const SizedBox(height: 5),
                                  SlotLabel(q.short ?? q.label, style: text.labelMedium),
                                ]),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ])),
              ),
            for (final (n, i) in rows.indexed)
              if (i.divider)
                Divider(height: 13, color: p.border.withValues(alpha: .6))
              else if (i.header) ...[
                // Small and grey, with a line under the sheet's own title, so it doesn't read as one more option.
                Padding(
                  padding: EdgeInsets.fromLTRB(20, n == 0 ? 0 : 10, 20, 8),
                  child: Text(i.label, maxLines: 2, overflow: TextOverflow.ellipsis, style: text.labelLarge?.copyWith(color: p.muted)),
                ),
                if (n == 0 && rows.length > 1 && !rows[1].divider) Divider(height: 9, color: p.border.withValues(alpha: .6)),
              ] else
                ListTile(
                  minTileHeight: 50,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                  leading: i.icon == null ? null : Icon(i.icon, color: i.danger ? p.s.error : p.muted),
                  // Ticked rows keep their colours: an accent near red would read like Delete.
                  selectedColor: p.s.onSurface,
                  selectedTileColor: Colors.transparent,
                  title: Text(i.label, style: TextStyle(color: i.danger ? p.s.error : null, fontWeight: i.checked ? FontWeight.w700 : null)),
                  trailing: i.checked
                      ? Icon(Icons.check, color: p.s.primary)
                      : i.hint.isEmpty ? null : Text(i.hint, style: text.bodyMedium?.copyWith(color: p.muted)),
                  selected: i.checked,
                  enabled: i.run != null,
                  onTap: () => Navigator.pop(c, i),
                ),
          ]),
        ),
      );
    },
  );
  a?.run?.call();
}

/// iOS-style popover growing out of the touched control. [context] must be that control's
/// (or [at] the touch point), not the page's.
Future<MenuAct?> _popover(BuildContext context, Offset? at, Widget? top, List<MenuAct> quick, List<MenuAct> rows) {
  var anchor = Rect.zero;
  if (at != null && at != Offset.zero) {
    anchor = at & Size.zero;
  } else {
    final b = context.findRenderObject() as RenderBox;
    anchor = b.localToGlobal(Offset.zero) & b.size;
  }
  final screen = MediaQuery.sizeOf(context);
  final whole = anchor.width > screen.width * .9 && anchor.height > screen.height * .6;
  assert(!whole, 'A menu was opened with the context of a page; pass the tapped control\'s context.');
  if (whole) anchor = screen.center(Offset.zero) & Size.zero;
  return showGeneralDialog<MenuAct>(
    context: context,
    useRootNavigator: true,
    barrierDismissible: true,
    barrierLabel: tr('Close menu'),
    barrierColor: Colors.black38,
    transitionDuration: Motion.of(Motion.medium),
    transitionBuilder: (c, a, _, child) {
      final size = MediaQuery.sizeOf(c), from = anchor.center;
      return FadeTransition(
        opacity: CurvedAnimation(parent: a, curve: Curves.easeOut),
        child: ScaleTransition(
          alignment: Alignment(from.dx / size.width * 2 - 1, from.dy / size.height * 2 - 1),
          scale: Tween(begin: .4, end: 1.0).animate(CurvedAnimation(parent: a, curve: Curves.easeOutCubic)),
          child: child,
        ),
      );
    },
    pageBuilder: (c, _, _) {
      final p = Palette(c), text = Theme.of(c).textTheme;
      Widget item(MenuAct i) => InkWell(
            onTap: i.run == null ? null : () => Navigator.pop(c, i),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 46),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                child: Row(children: [
                  Expanded(
                    child: Text(i.label,
                        style: text.bodyLarge?.copyWith(
                            color: i.run == null ? p.muted : i.danger ? p.s.error : null, fontWeight: i.checked ? FontWeight.w600 : null)),
                  ),
                  if (i.hint.isNotEmpty) Padding(padding: const EdgeInsets.only(left: 12), child: Text(i.hint, style: text.bodyMedium?.copyWith(color: p.muted))),
                  if (i.checked)
                    Padding(padding: const EdgeInsets.only(left: 12), child: Icon(Icons.check, size: 20, color: p.s.primary))
                  else if (i.icon != null)
                    Padding(padding: const EdgeInsets.only(left: 12), child: Icon(i.icon, size: 20, color: i.danger ? p.s.error : p.s.onSurface)),
                ]),
              ),
            ),
          );
      final children = <Widget>[];
      for (final (n, i) in rows.indexed) {
        if (i.divider) {
          children.add(Container(height: 7, color: p.s.surfaceContainerLowest.withValues(alpha: .7)));
        } else if (i.header) {
          children.add(Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
            child: Text(i.label, maxLines: 2, overflow: TextOverflow.ellipsis, style: text.labelMedium?.copyWith(color: p.muted)),
          ));
        } else {
          if (n > 0 && !rows[n - 1].divider && !rows[n - 1].header) children.add(Divider(height: 1, color: p.border.withValues(alpha: .5)));
          children.add(item(i));
        }
      }
      final ios = iosStyle(c);
      final card = Material(
        color: p.s.surfaceContainerHigh,
        elevation: 14,
        shadowColor: Colors.black54,
        borderRadius: BorderRadius.circular(ios ? Radii.group : Radii.lg),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          width: math.min(300, MediaQuery.sizeOf(c).width - 24),
          child: SingleChildScrollView(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
              if (top != null) Padding(padding: const EdgeInsets.all(14), child: top),
              if (quick.isNotEmpty && ios)
                // Apple's row of actions above a menu: cells split by hairlines, no boxes.
                IntrinsicHeight(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  for (final (n, q) in quick.indexed) ...[
                    if (n > 0) VerticalDivider(width: .5, thickness: .5, color: p.border),
                    Expanded(
                      child: InkWell(
                        onTap: q.run == null ? null : () => Navigator.pop(c, q),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(4, 12, 4, 10),
                          child: Column(children: [
                            Icon(q.icon, size: 22, color: q.danger ? p.s.error : p.s.onSurface),
                            const SizedBox(height: 4),
                            SlotLabel(q.short ?? q.label, style: text.labelMedium),
                          ]),
                        ),
                      ),
                    ),
                  ],
                ]))
              else if (quick.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                  child: IntrinsicHeight(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    for (final q in quick)
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 3),
                          child: Material(
                            color: p.s.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(Radii.md),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              onTap: q.run == null ? null : () => Navigator.pop(c, q),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(vertical: 10),
                                child: Column(children: [
                                  Icon(q.icon, size: 21, color: p.s.primary),
                                  const SizedBox(height: 4),
                                  SlotLabel(q.short ?? q.label, style: text.labelMedium),
                                ]),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ])),
                ),
              if ((top != null || quick.isNotEmpty) && children.isNotEmpty) Container(height: 7, color: p.s.surfaceContainerLowest.withValues(alpha: .7)),
              ...children,
            ]),
          ),
        ),
      );
      return SafeArea(child: CustomSingleChildLayout(delegate: _NextTo(anchor, MediaQuery.paddingOf(c)), child: card));
    },
  );
}

/// Below the anchor if there's room, otherwise above, otherwise beside it; lined
/// up with the anchor's left edge, or its right edge in the right half.
class _NextTo extends SingleChildLayoutDelegate {
  final Rect anchor;
  final EdgeInsets pad;
  const _NextTo(this.anchor, this.pad);

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints c) => BoxConstraints.loose(Size(c.maxWidth - 24, c.maxHeight - 24));

  @override
  Offset getPositionForChild(Size size, Size child) {
    const gap = 8.0, m = 12.0;
    final a = anchor.shift(Offset(-pad.left, -pad.top));
    double clampX(double x) => x.clamp(m, math.max(m, size.width - child.width - m));
    double clampY(double y) => y.clamp(m, math.max(m, size.height - child.height - m));
    final x = clampX(a.center.dx > size.width / 2 ? a.right - child.width : a.left);
    if (a.bottom + gap + child.height <= size.height - m) return Offset(x, a.bottom + gap);
    if (a.top - gap - child.height >= m) return Offset(x, a.top - gap - child.height);
    final right = a.right + gap + child.width <= size.width - m;
    return Offset(right ? a.right + gap : clampX(a.left - gap - child.width), clampY(a.top));
  }

  @override
  bool shouldRelayout(_NextTo old) => old.anchor != anchor || old.pad != pad;
}

/// Not `Navigator.canPop`: that's also true for a page showing behind one being swiped away.
bool hasPageBelow(BuildContext context) => ModalRoute.of(context)?.impliesAppBarDismissal ?? false;

/// For a list over what stays in sight. On phones a sheet over the lower part of the screen, which a
/// pull makes taller, or a panel at the end of one held sideways; elsewhere as [showPanel].
/// [builder]'s list takes the controller it's given.
Future<T?> showListPanel<T>(BuildContext context, {required Widget Function(BuildContext, ScrollController?) builder}) {
  if (isDesktop(context) || isTablet(context)) return showPanel<T>(context, builder: (c) => builder(c, null));
  final view = MediaQuery.sizeOf(context);
  if (view.width > view.height) {
    return showDialog<T>(
      animationStyle: Motion.popup,
      context: context,
      useRootNavigator: true,
      useSafeArea: false,
      builder: (c) => Align(
        alignment: AlignmentDirectional.centerEnd,
        child: SizedBox(
          width: SidePanel.width + MediaQuery.paddingOf(c).right,
          height: double.infinity,
          child: Material(
            color: Palette(c).s.surfaceContainerLow,
            clipBehavior: Clip.antiAlias,
            borderRadius: const BorderRadiusDirectional.horizontal(start: Radius.circular(Radii.xl)),
            child: SafeArea(left: false, minimum: const EdgeInsets.only(top: 12), child: builder(c, null)),
          ),
        ),
      ),
    );
  }
  return showModalBottomSheet<T>(
    sheetAnimationStyle: Motion.popup,
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    // The sheet moves by itself.
    enableDrag: false,
    backgroundColor: Colors.transparent,
    elevation: 0,
    builder: (_) => _PulledSheet(builder),
  );
}

class _PulledSheet extends StatefulWidget {
  const _PulledSheet(this.builder);
  final Widget Function(BuildContext, ScrollController?) builder;

  @override
  State<_PulledSheet> createState() => _PulledSheetState();
}

class _PulledSheetState extends State<_PulledSheet> {
  static const _gone = .25, _low = .6, _tall = .94, _fling = 300.0;
  final _sheet = DraggableScrollableController();

  @override
  void dispose() {
    _sheet.dispose();
    super.dispose();
  }

  void _to(double size) {
    size == _gone ? Navigator.pop(context) : unawaited(Motion.sheet(_sheet, size));
  }

  void _pulled(DragUpdateDetails d) => _sheet.jumpTo((_sheet.size - _sheet.pixelsToSize(d.delta.dy)).clamp(_gone + .01, _tall));

  void _let(DragEndDetails d) {
    final v = d.primaryVelocity ?? 0, now = _sheet.size;
    if (v.abs() > _fling) return _to(v < 0 ? _tall : now > _low + .02 ? _low : _gone);
    _to([_gone, _low, _tall].reduce((a, b) => (a - now).abs() <= (b - now).abs() ? a : b));
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), ios = iosStyle(context);
    const inset = Glass.inset * 2;
    return DraggableScrollableSheet(
      controller: _sheet,
      expand: false,
      initialChildSize: _low,
      minChildSize: _gone,
      maxChildSize: _tall,
      snap: true,
      snapSizes: const [_low],
      builder: (c, scroll) => Padding(
        padding: ios ? const EdgeInsets.fromLTRB(inset, 0, inset, inset) : EdgeInsets.zero,
        child: Material(
          color: p.s.surfaceContainerLow,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
              borderRadius: ios ? BorderRadius.circular(Radii.sheet) : const BorderRadius.vertical(top: Radius.circular(Radii.xl))),
          child: GestureDetector(
            excludeFromSemantics: true,
            onVerticalDragUpdate: _pulled,
            onVerticalDragEnd: _let,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              AnimatedBuilder(
                animation: _sheet,
                builder: (_, _) {
                  final tall = _sheet.isAttached && _sheet.size > (_low + _tall) / 2;
                  return Semantics(
                    button: true,
                    label: tall ? tr('Make shorter') : tr('Make taller'),
                    child: InkWell(
                      onTap: () => _to(tall ? _low : _tall),
                      child: SizedBox(
                        height: 48,
                        child: Center(
                          child: Container(
                            width: 36,
                            height: 5,
                            decoration: ShapeDecoration(color: p.s.onSurface.withValues(alpha: .3), shape: const StadiumBorder()),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
              Expanded(child: widget.builder(c, scroll)),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Bottom sheet on phones. On tablets a centered card, since a stretched sheet is hard to reach. A
/// window of at most [window] on computers, which have no sheets.
Future<T?> showPanel<T>(BuildContext context,
    {required WidgetBuilder builder, double heightFactor = .94, double maxWidth = 680, bool handle = false, Size window = const Size(680, 760)}) {
  if (isDesktop(context)) {
    return showDialog<T>(
      animationStyle: Motion.popup,
      context: context,
      builder: (c) => Dialog(
          clipBehavior: Clip.antiAlias, child: ConstrainedBox(constraints: BoxConstraints.loose(window), child: builder(c))),
    );
  }
  if (isTablet(context)) {
    return showDialog<T>(
      animationStyle: Motion.popup,
      context: context,
      useRootNavigator: true,
      builder: (c) => Dialog(
        clipBehavior: Clip.antiAlias,
        insetPadding: const EdgeInsets.all(32),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.xl)),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: math.min(maxWidth, 620), maxHeight: math.min(MediaQuery.sizeOf(c).height * .86, 820)),
          child: builder(c),
        ),
      ),
    );
  }
  if (iosStyle(context)) {
    // Apple's sheet: inset from the screen's edges, round as the phone, with a grabber.
    return showModalBottomSheet<T>(
      sheetAnimationStyle: Motion.popup,
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      elevation: 0,
      constraints: BoxConstraints(maxWidth: maxWidth),
      builder: (c) {
        final p = Palette(c);
        return FractionallySizedBox(
          heightFactor: heightFactor,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(Glass.inset * 2, 0, Glass.inset * 2, Glass.inset * 2),
            child: Material(
              color: p.s.surfaceContainerLow,
              clipBehavior: Clip.antiAlias,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.sheet)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Center(
                  child: Container(
                    margin: const EdgeInsets.only(top: 6, bottom: 4),
                    width: 36,
                    height: 5,
                    decoration: ShapeDecoration(color: p.s.onSurface.withValues(alpha: .3), shape: const StadiumBorder()),
                  ),
                ),
                Expanded(child: builder(c)),
              ]),
            ),
          ),
        );
      },
    );
  }
  return showModalBottomSheet<T>(
    sheetAnimationStyle: Motion.popup,
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: handle,
    constraints: BoxConstraints(maxWidth: maxWidth),
    builder: (c) => FractionallySizedBox(heightFactor: heightFactor, child: builder(c)),
  );
}

/// Beside what it changes, at the window's end: on computers, where a sheet would hide it.
class SidePanel extends StatelessWidget {
  const SidePanel({super.key, required this.title, required this.onClose, this.actions = const [], this.footer, this.line = true, required this.child});
  final String title;
  final VoidCallback onClose;
  final List<Widget> actions;
  final Widget? footer;

  /// At its edge, where nothing else draws one.
  final bool line;

  /// Scrolls by itself.
  final Widget child;

  static const width = 340.0;

  @override
  Widget build(BuildContext context) {
    final p = Palette(context);
    return Container(
      decoration: BoxDecoration(color: p.sidebar, border: line ? Border(left: BorderSide(color: p.border)) : null),
      child: Material(type: MaterialType.transparency, child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
          child: Row(children: [
            Expanded(child: Text(title, style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700))),
            ...actions,
            IconButton(tooltip: tr('Close'), icon: const Icon(Icons.close, size: 20), onPressed: onClose),
          ]),
        ),
        Expanded(child: child),
        if (footer case final f?)
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(border: Border(top: BorderSide(color: p.border))),
            child: f,
          ),
      ])),
    );
  }
}

/// iOS style: the × that closes a sheet, in a glass circle. Nothing otherwise (a swipe or a tap
/// outside closes it).
Widget sheetClose(BuildContext context) => !iosStyle(context)
    ? const SizedBox.shrink()
    : Padding(
        padding: const EdgeInsets.only(left: 4),
        child: GlassGroup([IconButton(tooltip: tr('Close'), icon: const Icon(Icons.close), onPressed: () => Navigator.of(context).maybePop())],
            blur: false),
      );

/// The arrow of a row that opens a list of choices: › in the iOS style, ▾ otherwise.
Widget choiceArrow(BuildContext context) {
  final muted = Palette(context).muted;
  return iosStyle(context) ? Icon(Icons.chevron_right, size: 20, color: muted) : Icon(Icons.arrow_drop_down, color: muted);
}

/// An [IconButton] for rows repeated down a list, at about a third of its widgets: a series page
/// opening built one per chapter row and went over a phone's frame budget. Same 48 px target and
/// name; the tooltip shows on hover only, as an IconButton's would on touch only by long-press.
class RowIconButton extends StatelessWidget {
  final Widget icon;
  final String tooltip;
  final VoidCallback onPressed;
  const RowIconButton({super.key, required this.icon, required this.tooltip, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    final button = Semantics(
      button: true,
      label: tooltip,
      excludeSemantics: true,
      child: InkResponse(
        onTap: onPressed,
        radius: 22,
        child: SizedBox.square(
          dimension: 48,
          child: Center(child: IconTheme.merge(data: IconThemeData(color: Palette(context).s.onSurfaceVariant, size: 24), child: icon)),
        ),
      ),
    );
    return isDesktop(context) ? Tooltip(message: tooltip, child: button) : button;
  }
}

class MenuButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final String? label;
  final List<MenuAct> Function() items;
  final bool pill; // touch: keep the label
  const MenuButton(this.icon, this.tooltip, this.items, {super.key, this.label, this.pill = false});
  @override
  Widget build(BuildContext context) => Builder(
        builder: (c) => label != null && isDesktop(context)
            ? Tooltip(
                message: tooltip,
                child: TextButton.icon(
                    icon: Icon(icon, size: 18),
                    label: Row(mainAxisSize: MainAxisSize.min, children: [Text(label!), const Icon(Icons.arrow_drop_down, size: 18)]),
                    onPressed: () => showActions(c, items())))
            : label != null && pill
                ? PillButton(icon, label!, () => showActions(c, items()), tooltip: tooltip)
                : IconButton(tooltip: tooltip, icon: Icon(icon, size: isDesktop(context) ? 20 : 23), onPressed: () => showActions(c, items())),
      );
}

class PillButton extends StatelessWidget {
  final IconData? icon;
  final String label;
  final String? tooltip;
  final VoidCallback? onPressed;
  final bool on, menu;
  const PillButton(this.icon, this.label, this.onPressed, {super.key, this.tooltip, this.on = false, this.menu = true});

  /// How far a touch reaches past the drawn pill, above and below, so it can be hit like any
  /// other touch control though it's drawn smaller.
  static double reach(BuildContext context) => isDesktop(context) ? 0 : 4;

  @override
  Widget build(BuildContext context) {
    final r = reach(context);
    final pill = _pill(context);
    if (r == 0) return pill;
    return MergeSemantics(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onPressed,
        excludeFromSemantics: true,
        child: Padding(padding: EdgeInsets.symmetric(vertical: r), child: pill),
      ),
    );
  }

  Widget _pill(BuildContext context) {
    final p = Palette(context), fg = on ? p.s.onPrimaryContainer : p.s.onSurface;
    return Tooltip(
      message: tooltip ?? label,
      child: Material(
        color: on ? p.s.primaryContainer : p.s.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(Radii.md),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPressed,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 40),
            child: Padding(
              padding: EdgeInsets.only(left: 12, right: menu ? 6 : 12),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                if (icon != null) ...[Icon(icon, size: 18, color: on ? fg : p.muted), const SizedBox(width: 8)],
                Text(label, style: Theme.of(context).textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600, color: fg)),
                if (menu) Icon(Icons.arrow_drop_down, size: 20, color: on ? fg : p.muted),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// Frosted glass over the page (`nav.frosted`) or solid. Islands under one [BackdropGroup]
/// share a blur pass. Without [blur] (on an opaque bar, where nothing passes behind) it's the
/// same colour with no blur to pay for.
Widget glass(BuildContext context, OutlinedBorder shape,
    {double? width, double? height, EdgeInsets? padding, double shadow = .22, bool blur = true, required Widget child}) {
  final p = Palette(context), frost = app.settings.b('nav.frosted');
  final tinted = p.s.surfaceContainerHigh.withValues(alpha: Glass.tint);
  final surface = Container(
    width: width,
    height: height,
    padding: padding,
    decoration: ShapeDecoration(
        color: !frost
            ? p.s.surfaceContainerHigh
            : blur
                ? tinted
                : Color.alphaBlend(tinted, Theme.of(context).scaffoldBackgroundColor),
        shape: shape),
    // Drawn over the content, so the outline takes no room from it.
    foregroundDecoration: ShapeDecoration(shape: shape.copyWith(side: BorderSide(color: p.border.withValues(alpha: frost ? .45 : .6)))),
    child: child,
  );
  // The shadow sits outside the clip, and stays light since it shows through the glass.
  return DecoratedBox(
    decoration: ShapeDecoration(
      shape: shape,
      shadows: [BoxShadow(color: Colors.black.withValues(alpha: frost ? shadow / 2 : shadow), blurRadius: 16, offset: const Offset(0, 4))],
    ),
    child: !frost || !blur
        ? surface
        : ClipPath(
            clipper: ShapeBorderClipper(shape: shape),
            child: BackdropFilter.grouped(filter: ImageFilter.blur(sigmaX: Glass.blur, sigmaY: Glass.blur), child: surface),
          ),
  );
}
