part of 'kit.dart';

/// LayoutBuilder for width only. The height changes every frame while the bars fold, and a
/// LayoutBuilder rebuilt the whole page each time.
class WidthBuilder extends StatelessWidget {
  final Widget Function(BuildContext context, double width) builder;
  const WidthBuilder({super.key, required this.builder});
  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (_, box) => _ByWidth(box.maxWidth, builder));
}

/// [WidthBuilder] for slivers. SliverLayoutBuilder runs every scroll frame since the offset is
/// part of its constraints.
class SliverWidthBuilder extends StatelessWidget {
  final Widget Function(BuildContext context, double width) builder;
  const SliverWidthBuilder({super.key, required this.builder});
  @override
  Widget build(BuildContext context) => SliverLayoutBuilder(builder: (_, box) => _ByWidth(box.crossAxisExtent, builder));
}

class _ByWidth extends StatefulWidget {
  final double width;
  final Widget Function(BuildContext, double) builder;
  const _ByWidth(this.width, this.builder);
  @override
  State<_ByWidth> createState() => _ByWidthState();
}

class _ByWidthState extends State<_ByWidth> {
  Widget? _built;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _built = null;
  }

  @override
  void didUpdateWidget(_ByWidth old) {
    super.didUpdateWidget(old);
    if (old.width != widget.width || old.builder != widget.builder) _built = null;
  }

  // Same instance, so Flutter skips the subtree.
  @override
  Widget build(BuildContext context) => _built ??= widget.builder(context, widget.width);
}

/// Refuses Back while a menu or sheet is open over the page or the page is off screen (under
/// the reader, in a hidden section), so Back falls through to the root navigator. Android's
/// back swipe goes to each navigator's top page, which can't see the root's popups.
class PopupAwareTransitions extends PageTransitionsBuilder {
  final PageTransitionsBuilder inner;
  const PopupAwareTransitions(this.inner);
  @override
  DelegatedTransitionBuilder? get delegatedTransition => inner.delegatedTransition;
  @override
  Duration get transitionDuration => inner.transitionDuration;
  @override
  Duration get reverseTransitionDuration => inner.reverseTransitionDuration;
  @override
  Widget buildTransitions<T>(PageRoute<T> route, BuildContext context, Animation<double> animation,
          Animation<double> secondaryAnimation, Widget child) =>
      ValueListenableBuilder<int>(
        valueListenable: nav.popups.count,
        builder: (context, open, c) => PopScope(canPop: open == 0 && TickerMode.valuesOf(context).enabled, child: c!),
        child: inner.buildTransitions(route, context, animation, secondaryAnimation, child),
      );
}

/// Opening or leaving a page brings the bars back, or a page too short to scroll could leave
/// them hidden for good.
class ShowBarsOnNavigation extends NavigatorObserver {
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => nav.showBars();
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => nav.showBars();
  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) => nav.showBars();
  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) => nav.showBars();
}

/// False for pages in background sections. Those stay laid out, and a short page there kept
/// bringing the bars back.
bool onScreen(BuildContext? c) => c != null && c.mounted && TickerMode.valuesOf(c).enabled;

var _userScrolling = false;

/// Folds the bottom bar with the finger on touch; a scroll that stops halfway settles it. The bar
/// floats over the page and lists leave [BarRoom] free at their end, so the bar is never folded
/// further than that room is still below the screen: it comes back as the end comes in, and
/// stays on a page with no more to scroll than its own height.
bool barsFollowScroll(Notification n, double room) {
  final (c, m) = switch (n) {
    ScrollNotification(:final context, :final metrics) => (context, metrics),
    ScrollMetricsNotification(:final context, :final metrics) => (context, metrics),
    _ => (null, null),
  };
  if (m == null || room <= 0 || nav.bars.lent.value != null || !onScreen(c) || m.axis != Axis.vertical || _inVerticalPage(c!) || !app.settings.b('ui.hideBars')) {
    return false;
  }
  final most = ((m.maxScrollExtent - m.pixels) / room).clamp(0.0, 1.0);
  switch (n) {
    case UserScrollNotification():
      // Includes the fling; scrolls started by the app stay idle.
      _userScrolling = n.direction != ScrollDirection.idle;
    case ScrollEndNotification():
      final h = nav.bars.hidden;
      if (h > 0 && h < 1) nav.bars.value = h < .5 || most < 1;
    case ScrollUpdateNotification(:final scrollDelta?):
      var h = nav.bars.hidden;
      if ((_userScrolling || n.dragDetails != null) && m.maxScrollExtent > room) {
        if (m.pixels <= m.minScrollExtent) {
          h = 0;
        } else if (!(m.pixels > m.maxScrollExtent && scrollDelta < 0)) {
          // Bouncing back from overscroll isn't scrolling up.
          h += scrollDelta / room;
        }
      }
      nav.bars.follow(math.min(h, most));
    case ScrollMetricsNotification() when nav.bars.hidden > most:
      // The page got shorter under a folded bar. A moving one does so by a rounding error too, and
      // sliding the bar up then would work against the scroll that folds it.
      if (Scrollable.maybeOf(c)?.position.isScrollingNotifier.value ?? false) {
        nav.bars.follow(most);
      } else {
        nav.showBars();
      }
    default:
  }
  return false;
}

// A scrollable inside a page that scrolls the same way (a SelectableText's) isn't the page:
// one built mid-scroll brought the bars back.
bool _inVerticalPage(BuildContext c) {
  final own = Scrollable.maybeOf(c);
  final outer = own == null ? null : Scrollable.maybeOf(own.context);
  return outer != null && outer.position.axis == Axis.vertical;
}

/// The bottom bar, folding away while the bars are hidden. It floats over the page, so the page
/// keeps its size.
class HidingBar extends StatelessWidget {
  final Widget child;
  const HidingBar({super.key, required this.child});

  @override
  Widget build(BuildContext context) => Watch(
        on: [nav.bars, app.settings.part('ui.hideBars'), ...Motion.parts],
        builder: (context, child) => ClipRect(
          child: AnimatedAlign(
            duration: nav.bars.animated ? Motion.of(Motion.medium) : Duration.zero,
            curve: Curves.easeOut,
            alignment: Alignment.topCenter,
            heightFactor: app.settings.b('ui.hideBars') ? 1 - nav.bars.hidden : 1,
            child: child,
          ),
        ),
        child: _LentBar(child: child),
      );
}

/// The bar, or what it gave its place to.
class _LentBar extends StatelessWidget {
  const _LentBar({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Watch(
        on: [nav.bars.lent, for (final k in const ['ui.style', 'ui.layout', 'nav.frosted']) app.settings.part(k), ...Motion.parts],
        builder: (context, bar) {
          final lent = nav.bars.lent.value, away = lent != null, inset = MediaQuery.paddingOf(context).bottom;
          return Stack(children: [
            IgnorePointer(
              ignoring: away,
              child: ExcludeFocus(
                excluding: away,
                child: ExcludeSemantics(
                  excluding: away,
                  child: AnimatedOpacity(opacity: away ? 0 : 1, duration: Motion.of(Motion.medium), child: bar),
                ),
              ),
            ),
            Positioned.fill(
              child: AnimatedSwitcher(
                duration: Motion.of(Motion.medium),
                transitionBuilder: (child, shown) => FadeTransition(
                  opacity: shown,
                  child: SlideTransition(position: Tween(begin: const Offset(0, .3), end: Offset.zero).animate(CurvedAnimation(parent: shown, curve: Curves.easeOut)), child: child),
                ),
                child: lent == null
                    ? const SizedBox.shrink()
                    : iosStyle(context)
                        ? Padding(
                            padding: EdgeInsets.fromLTRB(14, 6, 14, math.max(8, inset)),
                            child: glass(context, const StadiumBorder(), child: Material(type: MaterialType.transparency, child: lent)),
                          )
                        : Material(
                            color: NavigationBarTheme.of(context).backgroundColor ?? Theme.of(context).colorScheme.surfaceContainer,
                            child: Padding(padding: EdgeInsets.only(top: 8, bottom: inset), child: lent),
                          ),
              ),
            ),
          ]);
        },
        child: child,
      );
}

/// Height of the bottom bar floating over the page, left free at the end of lists so their last
/// rows can scroll out from under it. Constant while the bar folds, so lists keep their length.
/// [inset] is the screen's bottom inset, which the bar covers while shown.
class BarRoom extends InheritedWidget {
  final double height, inset;
  const BarRoom({super.key, required this.height, required this.inset, required super.child});
  static double of(BuildContext c) => c.dependOnInheritedWidgetOfExactType<BarRoom>()?.height ?? 0;
  @override
  bool updateShouldNotify(BarRoom old) => old.height != height || old.inset != inset;
}

EdgeInsets withBarRoom(BuildContext c, EdgeInsets e) => e.copyWith(bottom: e.bottom + BarRoom.of(c));

/// Pads [child] clear of the bar, following it as it folds, and of the inset it leaves uncovered.
/// Pages under the bar get no bottom inset of their own.
class UncoveredBottom extends StatelessWidget {
  final Widget child;
  const UncoveredBottom({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final room = context.dependOnInheritedWidgetOfExactType<BarRoom>();
    return Watch(
      on: [nav.bars, app.settings.part('ui.hideBars'), ...Motion.parts],
      builder: (context, child) {
        final shown = app.settings.b('ui.hideBars') ? 1 - nav.bars.hidden : 1.0;
        return AnimatedPadding(
          duration: nav.bars.animated ? Motion.of(Motion.medium) : Duration.zero,
          curve: Curves.easeOut,
          padding: EdgeInsets.only(bottom: room == null ? 0 : math.max(room.inset, room.height * shown)),
          child: child,
        );
      },
      child: child,
    );
  }
}

/// Reports its child's height, which stays full while the bar is folded.
class Measured extends SingleChildRenderObjectWidget {
  final void Function(double) onHeight;
  const Measured(this.onHeight, Widget child, {super.key}) : super(child: child);
  @override
  RenderObject createRenderObject(BuildContext context) => RenderMeasured(onHeight);
  @override
  void updateRenderObject(BuildContext context, RenderMeasured renderObject) => renderObject.onHeight = onHeight;
}

class RenderMeasured extends RenderProxyBox {
  void Function(double) onHeight;
  RenderMeasured(this.onHeight);
  @override
  void performLayout() {
    super.performLayout();
    onHeight(size.height);
  }
}

/// True while no dialog, menu or reader covers the shell.
bool rootIsCurrent = true;
