part of 'kit.dart';

/// The menu of computers: under what was clicked, all of it there at once.
Future<MenuAct?> _dropMenu(BuildContext context, List<MenuAct> items, {Offset? at, double? width}) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  final over = navigator.overlay!.context.findRenderObject()! as RenderBox;
  final Rect anchor;
  if (at != null) {
    anchor = over.globalToLocal(at) & Size.zero;
  } else {
    final box = context.findRenderObject()! as RenderBox;
    anchor = box.localToGlobal(Offset.zero, ancestor: over) & box.size;
  }
  final view = View.of(context).viewId;
  final route = _DropRoute(items, anchor, width, InheritedTheme.capture(from: context, to: navigator.context),
      MaterialLocalizations.of(context).modalBarrierDismissLabel);
  final picked = await navigator.push(route);
  final beside = route.pressed;
  if (picked == null && beside != null && (at != null || !anchor.contains(over.globalToLocal(beside)))) _openAt(beside, view);
  return picked;
}

/// The click that closed a menu opens the one of the button it was on.
void _openAt(Offset at, int view) {
  WidgetsBinding.instance
    ..addPostFrameCallback((_) {
      final hit = HitTestResult();
      WidgetsBinding.instance.hitTestInView(hit, at, view);
      for (final e in hit.path) {
        if (e.target case RenderMetaData(metaData: _Opens(:final open))) return open();
      }
    })
    ..scheduleFrame();
}

class _Opens {
  const _Opens(this.open);
  final VoidCallback open;
}

class _DropRoute extends PopupRoute<MenuAct> {
  _DropRoute(this.items, this.anchor, this.width, this.themes, this.barrierLabel);
  final List<MenuAct> items;
  final Rect anchor;
  final double? width;
  final CapturedThemes themes;

  /// Where a click beside the menu was.
  Offset? pressed;

  @override
  final String barrierLabel;
  @override
  Color? get barrierColor => null;
  @override
  bool get barrierDismissible => true;
  @override
  Duration get transitionDuration => Duration.zero;

  @override
  Widget buildModalBarrier() => Listener(
        onPointerDown: (e) => pressed = e.buttons == kPrimaryButton ? e.position : null,
        child: super.buildModalBarrier(),
      );

  @override
  Widget buildPage(BuildContext context, Animation<double> _, Animation<double> _) =>
      CustomSingleChildLayout(delegate: _Under(anchor), child: themes.wrap(_DropMenu(items, width)));
}

/// Under the anchor, or over it where there's more room, and never on it; from its left edge, or
/// to its right one where that doesn't fit.
class _Under extends SingleChildLayoutDelegate {
  const _Under(this.anchor);
  final Rect anchor;
  static const _edge = 8.0;

  double get _gap => anchor.isEmpty ? 0 : 4;
  double _below(Size s) => s.height - _edge - anchor.bottom - _gap;
  double get _above => anchor.top - _gap - _edge;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints c) {
    final all = c.maxHeight - _edge * 2;
    return BoxConstraints(
        maxWidth: c.maxWidth - _edge * 2, maxHeight: anchor.isEmpty ? all : math.max(_below(c.biggest), _above).clamp(math.min(all, 120), all));
  }

  @override
  Offset getPositionForChild(Size size, Size child) {
    double inside(double v, double room, double own) => v.clamp(_edge, math.max(_edge, room - own - _edge));
    final fits = anchor.left + child.width <= size.width - _edge;
    final under = child.height <= _below(size) || _below(size) >= _above;
    return Offset(inside(fits ? anchor.left : anchor.right - child.width, size.width, child.width),
        inside(under ? anchor.bottom + _gap : anchor.top - _gap - child.height, size.height, child.height));
  }

  @override
  bool shouldRelayout(_Under old) => old.anchor != anchor;
}

class _DropMenu extends StatefulWidget {
  const _DropMenu(this.items, this.width);
  final List<MenuAct> items;
  final double? width;

  @override
  State<_DropMenu> createState() => _DropMenuState();
}

class _DropMenuState extends State<_DropMenu> {
  late final _rows = [for (final i in widget.items) if (!i.divider && !i.header && i.run != null) i];
  late final _nodes = [for (final i in _rows) FocusNode(debugLabel: i.label)];
  late final _now = _rows.indexWhere((i) => i.checked);

  @override
  void initState() {
    super.initState();
    if (_now < 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_nodes[_now].context case final c? when mounted) unawaited(Scrollable.ensureVisible(c, alignment: .5));
    });
  }

  @override
  void dispose() {
    for (final n in _nodes) {
      n.dispose();
    }
    super.dispose();
  }

  void _go(int to) {
    final node = _nodes[to % _nodes.length]..requestFocus();
    for (final edge in [ScrollPositionAlignmentPolicy.keepVisibleAtEnd, ScrollPositionAlignmentPolicy.keepVisibleAtStart]) {
      if (node.context case final c?) unawaited(Scrollable.ensureVisible(c, alignmentPolicy: edge));
    }
  }

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent || _nodes.isEmpty) return KeyEventResult.ignored;
    final at = _nodes.indexWhere((n) => n.hasFocus), keys = HardwareKeyboard.instance;
    switch (e.logicalKey) {
      case LogicalKeyboardKey.arrowDown:
        _go(at + 1);
      case LogicalKeyboardKey.arrowUp:
        _go(at < 0 ? _nodes.length - 1 : at - 1);
      case LogicalKeyboardKey.home:
        _go(0);
      case LogicalKeyboardKey.end:
        _go(_nodes.length - 1);
      default:
        final typed = e.character?.trim().toLowerCase() ?? '';
        if (typed.isEmpty || keys.isControlPressed || keys.isMetaPressed || keys.isAltPressed) return KeyEventResult.ignored;
        for (var n = 1; n <= _rows.length; n++) {
          final to = (at + n) % _rows.length;
          if (_rows[to].label.toLowerCase().startsWith(typed)) {
            _go(to);
            break;
          }
        }
    }
    return KeyEventResult.handled;
  }

  Widget _row(BuildContext context, MenuAct i) {
    final p = Palette(context), text = Theme.of(context).textTheme, n = _rows.indexOf(i), off = i.run == null;
    return Listener(
      // Only a pointer that moves: rows scrolled under a resting one leave the keys' choice alone.
      onPointerHover: off ? null : (_) => _nodes[n].requestFocus(),
      child: Semantics(
        button: true,
        enabled: !off,
        selected: i.checked ? true : null,
        child: InkWell(
          focusNode: off ? null : _nodes[n],
          autofocus: !off && n == _now,
          canRequestFocus: !off,
          hoverColor: Colors.transparent,
          focusColor: p.s.onSurface.withValues(alpha: .1),
          onTap: off ? null : () => Navigator.pop(context, i),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 36),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Row(children: [
                SizedBox(
                    width: 28,
                    child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: i.checked
                            ? const Icon(Icons.check, size: 18)
                            : i.icon == null
                                ? null
                                : Icon(i.icon, size: 18, color: i.danger ? p.s.error : p.muted))),
                Expanded(
                    child: Text(i.label, maxLines: widget.width == null ? 1 : 2, overflow: TextOverflow.ellipsis,
                        style: text.bodyMedium?.copyWith(color: off ? p.muted : i.danger ? p.s.error : null))),
                if (i.hint.isNotEmpty) ...[const SizedBox(width: 24), Text(i.hint, style: text.bodySmall?.copyWith(color: p.muted))],
              ]),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), text = Theme.of(context).textTheme;
    final list = SingleChildScrollView(
      primary: false,
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final i in widget.items)
          if (i.divider)
            Divider(height: 9, color: p.border)
          else if (i.header)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
              child: Text(i.label, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: text.labelMedium?.copyWith(color: p.muted, fontWeight: FontWeight.w700)),
            )
          else
            _row(context, i),
      ]),
    );
    return Focus(
      autofocus: _now < 0,
      onKeyEvent: _key,
      child: Semantics(
        scopesRoute: true,
        namesRoute: true,
        explicitChildNodes: true,
        label: MaterialLocalizations.of(context).popupMenuLabel,
        child: Material(
          color: p.s.surfaceContainerHigh,
          elevation: 8,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.md), side: BorderSide(color: p.s.outlineVariant)),
          child: widget.width != null
              ? SizedBox(width: widget.width, child: list)
              : ConstrainedBox(constraints: const BoxConstraints(minWidth: 220, maxWidth: 380), child: IntrinsicWidth(child: list)),
        ),
      ),
    );
  }
}

/// A field that shows the choice made and opens the others: a menu as wide as itself on computers,
/// [showActions]' own elsewhere.
class ChoiceField<T> extends StatefulWidget {
  const ChoiceField({super.key, required this.value, required this.choices, required this.onPicked, this.label});
  final T value;
  final Map<T, String> choices;
  final ValueChanged<T> onPicked;
  final String? label;

  @override
  State<ChoiceField<T>> createState() => _ChoiceFieldState<T>();
}

class _ChoiceFieldState<T> extends State<ChoiceField<T>> {
  bool _focused = false, _hovered = false;

  void _open() => unawaited(showActions(context, width: context.size!.width, [
        if (widget.label case final l? when !isDesktop(context)) MenuAct.header(l),
        for (final MapEntry(:key, :value) in widget.choices.entries)
          MenuAct(value, () => widget.onPicked(key), checked: key == widget.value),
      ]));

  @override
  Widget build(BuildContext context) => MetaData(
        metaData: _Opens(_open),
        child: Semantics(
          button: true,
          child: InkWell(
            onTap: _open,
            onFocusChange: (on) => setState(() => _focused = on),
            onHover: (on) => setState(() => _hovered = on),
            borderRadius: BorderRadius.circular(Radii.md),
            child: InputDecorator(
              decoration: InputDecoration(labelText: widget.label),
              isFocused: _focused,
              isHovering: _hovered,
              child: Row(children: [
                Expanded(child: Text(widget.choices[widget.value] ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodyLarge)),
                Icon(Icons.arrow_drop_down, color: Palette(context).muted),
              ]),
            ),
          ),
        ),
      );
}
