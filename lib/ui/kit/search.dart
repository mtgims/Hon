part of 'kit.dart';

Widget _covered(Widget? search, Color color, Widget bar) =>
    search == null ? bar : Stack(children: [bar, Positioned.fill(child: _BarColor(color: color, child: search))]);

/// So a [BarSearch] covers what it grows over.
class _BarColor extends InheritedWidget {
  final Color color;
  const _BarColor({required this.color, required super.child});
  @override
  bool updateShouldNotify(_BarColor old) => old.color != color;
}

/// Search field that grows out of [from] over the title bar. Tapping away, Escape or Back
/// close it when empty; with text they only drop the keyboard, so the results stay.
class BarSearch extends StatefulWidget {
  final String hint;
  final TextEditingController controller;
  final FocusNode focus;
  final GlobalKey? from;
  final ValueChanged<String> onChanged;
  final VoidCallback onClosed; // after shrinking; the text is already cleared
  const BarSearch(this.hint,
      {super.key, required this.controller, required this.focus, this.from, required this.onChanged, required this.onClosed});
  @override
  State<BarSearch> createState() => BarSearchState();
}

class BarSearchState extends State<BarSearch> with SingleTickerProviderStateMixin {
  late final _grow = AnimationController(
      vsync: this, duration: Motion.of(Motion.medium));
  late final _curve = CurvedAnimation(parent: _grow, curve: Curves.easeOutCubic);
  Rect? _icon; // where [BarSearch.from] sits in this box
  var _measured = false, _closing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final me = context.findRenderObject() as RenderBox?, icon = widget.from?.currentContext?.findRenderObject() as RenderBox?;
      if (me != null && icon != null && icon.attached && icon.hasSize) {
        _icon = MatrixUtils.transformRect(icon.getTransformTo(me), Offset.zero & icon.size);
      }
      setState(() => _measured = true);
      _grow.forward();
      widget.focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _curve.dispose();
    _grow.dispose();
    super.dispose();
  }

  Future<void> close() async {
    if (_closing) return;
    _closing = true;
    widget.focus.unfocus();
    if (widget.controller.text.isNotEmpty) {
      widget.controller.clear();
      widget.onChanged('');
    }
    await _grow.reverse();
    if (mounted) widget.onClosed();
  }

  void _away() => widget.controller.text.isEmpty ? close() : widget.focus.unfocus();

  @override
  Widget build(BuildContext context) {
    final color = context.dependOnInheritedWidgetOfExactType<_BarColor>()?.color ?? Theme.of(context).scaffoldBackgroundColor;
    final field = TapRegion(
      onTapOutside: (_) => _away(),
      child: CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): close},
        child: SearchBox(widget.hint,
            controller: widget.controller,
            focus: widget.focus,
            width: double.infinity,
            onChanged: widget.onChanged,
            suffix: IconButton(tooltip: tr('Close search'), icon: const Icon(Icons.close, size: 18), onPressed: close)),
      ),
    );
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (done, _) => done ? null : close(),
      child: LayoutBuilder(builder: (_, box) {
        // Nothing until the button it grows from is found: a guess covered another button.
        if (!_measured) return const SizedBox.shrink();
        final w = box.maxWidth, side = isDesktop(context) ? 16.0 : 12.0;
        final icon = _icon ?? Rect.fromLTWH(w - 56, 0, 40, box.maxHeight);
        // iOS style: the buttons share a glass capsule, which a box sliding over would cut in two.
        // The whole bar fades instead, while the field grows from the button.
        final ios = iosStyle(context);
        return AnimatedBuilder(
          animation: _curve,
          builder: (_, child) {
            final t = _curve.value, shown = Opacity(opacity: t.clamp(0, 1), child: child);
            return Stack(children: [
              if (ios) Positioned.fill(child: Opacity(opacity: t.clamp(0, 1), child: ColoredBox(color: color))),
              Positioned(
                left: lerpDouble(icon.left, 0, t),
                right: lerpDouble(w - icon.right, 0, t),
                top: 0,
                bottom: 0,
                child: ios ? shown : ColoredBox(color: color, child: shown),
              ),
            ]);
          },
          child: Padding(padding: EdgeInsets.symmetric(horizontal: side), child: Center(child: field)),
        );
      }),
    );
  }
}

/// Whether the sidebar beside the page has its search box, so Search needs none of its own.
class SidebarSearch extends InheritedWidget {
  const SidebarSearch({super.key, required this.shown, required super.child});
  final bool shown;
  static bool of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<SidebarSearch>()?.shown ?? false;
  @override
  bool updateShouldNotify(SidebarSearch old) => old.shown != shown;
}

class SearchBox extends StatelessWidget {
  final String hint;
  final ValueChanged<String>? onChanged, onSubmitted;
  final TextEditingController? controller;
  final FocusNode? focus;
  final double width;
  final Widget? suffix;
  const SearchBox(this.hint, {super.key, this.onChanged, this.onSubmitted, this.controller, this.focus, this.width = 280, this.suffix});
  @override
  Widget build(BuildContext context) => ConstrainedBox(
        constraints: BoxConstraints(maxWidth: isDesktop(context) ? width : double.infinity),
        child: TextField(
          controller: controller,
          focusNode: focus,
          onChanged: onChanged,
          onSubmitted: onSubmitted,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(hintText: hint, prefixIcon: Icon(Icons.search, size: isDesktop(context) ? 18 : 22), suffixIcon: suffix),
        ),
      );
}

Map<String, (String, IconData)> get _layouts => {
  'cover': (tr('Cover and title'), Icons.grid_view), 'overlay': (tr('Title over cover'), Icons.photo),
  'bare': (tr('Cover only'), Icons.apps), 'list': (tr('Detailed list'), Icons.view_list),
};

Map<String, (String, IconData)> get gridLayouts => _layouts;
