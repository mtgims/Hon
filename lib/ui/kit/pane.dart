part of 'kit.dart';

class Pane extends StatelessWidget {
  final String title;
  final String? subtitle;
  final List<Widget> actions;
  final Widget? toolbar;
  final Widget body;
  final Widget? fab;
  final VoidCallback? onBack;
  /// Touch: key of the [PaneHeader] the page put at the top of its list, so the toolbar
  /// scrolls away with it.
  final GlobalKey? header;
  final List<Widget> compact;
  /// [BarSearch] shown over the title bar.
  final Widget? search;

  /// In the title's place; [title] is still the page's name.
  final Widget? heading;

  /// The room a [heading] has at its start for what lights up around its first word, which is in
  /// line with other pages' titles.
  static const headingInset = 10.0;

  /// Desktop: over what the page draws behind it, without a colour or a line of its own.
  final bool clear;

  /// On touch, drawn on the page's colour, behind its bar and what it holds.
  final Widget? behind;

  /// See [EdgeFade.from].
  final ValueGetter<double>? fadeFrom;

  /// How much of a desktop bar its buttons may take, without a [fab] beside them.
  static const actionsShare = .65;
  const Pane(
      {super.key,
      required this.title,
      this.subtitle,
      this.actions = const [],
      this.toolbar,
      required this.body,
      this.fab,
      this.onBack,
      this.header,
      this.compact = const [],
      this.search,
      this.heading,
      this.clear = false,
      this.behind,
      this.fadeFrom});

  String _mode(BuildContext context) {
    if (isDesktop(context)) return 'desktop';
    final top = onBack == null && !hasPageBelow(context);
    if (top && isTablet(context)) return 'tablet';
    if (top && iosStyle(context)) return heading != null || titleInBar(context, title, subtitle, actions) ? 'ios-inline' : 'ios';
    return 'phone';
  }

  @override
  Widget build(BuildContext context) => _FabFold(
      child: _PaneScope(
      mode: _mode(context),
      title: title,
      subtitle: subtitle,
      child: WidthBuilder(
      builder: (_, width) => _Narrow(
          value: width < 820,
          child: Builder(
              builder: (c) => header == null || isDesktop(c)
                  ? _build(c, width, null)
                  : _Linked(header: header!, builder: (c, link) => _build(c, width, link)))))));

  Widget _build(BuildContext context, double width, _Link? link) {
    final page = _page(context, width, link);
    if (behind == null || isDesktop(context)) return page;
    return ColoredBox(color: Theme.of(context).scaffoldBackgroundColor, child: Stack(fit: StackFit.expand, children: [behind!, page]));
  }

  Widget _page(BuildContext context, double width, _Link? link) {
    final under = behind == null ? null : Colors.transparent;
    final p = Palette(context), text = Theme.of(context).textTheme;
    final toolbar = link == null ? this.toolbar : null;
    final body = link == null ? this.body : link.wrap(this.body);
    final ios = iosStyle(context);
    final actions = link == null || compact.isEmpty
        ? this.actions
        : ios
            ? [link.compact(compact, glassy: true), const SizedBox(width: 8), barActions(context, this.actions)]
            : [link.compact(compact), ...this.actions];
    // Tablets get a large title at the top of a section, like iPad. Pages opened from it keep
    // the compact bar.
    if (isTablet(context) && onBack == null && !hasPageBelow(context)) {
      return Scaffold(
        backgroundColor: under,
        floatingActionButton: fab == null ? null : UncoveredBottom(child: fab!),
        body: SafeArea(
          bottom: false,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _covered(search, Theme.of(context).scaffoldBackgroundColor, Padding(
              padding: EdgeInsets.fromLTRB(heading == null ? 24 : 24 - headingInset, 14, 14, 6),
              child: Row(children: [
                Expanded(
                  child: heading ?? Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
                    if (subtitle != null)
                      Text(subtitle!, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodyMedium?.copyWith(color: p.muted)),
                  ]),
                ),
                if (ios && (link == null || compact.isEmpty)) barActions(context, actions) else ...actions,
              ]),
            )),
            if (toolbar != null) Padding(padding: const EdgeInsets.fromLTRB(24, 4, 24, 10), child: SizedBox(width: double.infinity, child: toolbar)),
            Expanded(child: ios ? EdgeFade(from: fadeFrom, child: body) : body),
          ]),
        ),
      );
    }
    if (ios && onBack == null && !hasPageBelow(context)) {
      // The small title is centered, so the compact icons go on the other side, like iOS.
      return _LargeTitle(
          inline: _mode(context) == 'ios-inline',
          title: title,
          heading: heading,
          subtitle: subtitle,
          actions: this.actions,
          leading: link == null || compact.isEmpty ? null : link.compact(compact, glassy: true),
          toolbar: toolbar,
          body: body,
          fab: fab,
          link: link,
          search: search,
          background: under,
          fadeFrom: fadeFrom);
    }
    if (!isDesktop(context)) {
      // iOS: the back chevron in a glass circle, the actions in a glass capsule.
      final back = onBack != null || (ios && hasPageBelow(context));
      final bar = AppBar(
          backgroundColor: under,
          leading: !back ? null : glassBack(context, onPressed: onBack) ?? BackButton(onPressed: onBack),
          leadingWidth: ios ? Glass.leadingWidth : null,
          toolbarHeight: ios ? Glass.bar + 4 : null,
          // Apple centres titles whatever the bar holds; Flutter only with fewer than two actions.
          centerTitle: ios ? heading == null : null,
          titleSpacing: heading == null ? null : NavigationToolbar.kMiddleSpacing - headingInset,
          title: heading ?? Column(crossAxisAlignment: ios ? CrossAxisAlignment.center : CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
            if (subtitle != null)
              Text(subtitle!, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodySmall?.copyWith(color: p.muted)),
          ]),
          actions: ios ? [barActions(context, actions), const SizedBox(width: Glass.margin)] : [...actions, const SizedBox(width: 4)],
        );
      return Scaffold(
        backgroundColor: under,
        appBar: search == null
            ? bar
            : PreferredSize(
                preferredSize: bar.preferredSize,
                child: Stack(children: [
                  bar,
                  Positioned.fill(
                      child: SafeArea(
                          bottom: false,
                          child: _BarColor(
                              color: AppBarTheme.of(context).backgroundColor ?? Theme.of(context).colorScheme.surface, child: search!))),
                ])),
        floatingActionButton: fab == null ? null : UncoveredBottom(child: fab!),
        body: Column(children: [
          if (toolbar != null) Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 10), child: SizedBox(width: double.infinity, child: toolbar)),
          Expanded(child: ios ? EdgeFade(from: fadeFrom, child: body) : body),
        ]),
      );
    }
    final canPop = hasPageBelow(context);
    return Scaffold(
      backgroundColor: clear ? Colors.transparent : p.page,
      body: SafeArea(left: false, right: false, bottom: false, child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _covered(search, clear ? null : p.page, Container(
          constraints: const BoxConstraints(minHeight: 60),
          padding: EdgeInsets.only(left: canPop ? 8 : heading == null ? 24 : 24 - Pane.headingInset, right: 16),
          // As high without the line, or the title moves as a page gets one.
          decoration: BoxDecoration(border: Border(bottom: toolbar == null ? BorderSide(color: clear ? Colors.transparent : p.border) : BorderSide.none)),
          child: Row(children: [
            if (canPop) ...[
              IconButton(
                  tooltip: tr('Back ({key})', {'key': switch (app.settings.keysFor('app.back').firstOrNull) { final k? => chordLabel(k), _ => tr('mouse back button') }}),
                  icon: const Icon(Icons.arrow_back),
                  onPressed: () => Navigator.of(context).maybePop()),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: heading ?? Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
                Flexible(
                  child: Tooltip(
                    message: title.length > 60 ? title : '',
                    child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: text.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
                  ),
                ),
                if (subtitle != null && !_Narrow.of(context)) ...[
                  const SizedBox(width: 12),
                  Flexible(
                      child: Text(subtitle!, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: text.bodyMedium?.copyWith(color: p.muted))),
                ],
              ]),
            ),
            const SizedBox(width: 12),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: width * (fab == null ? Pane.actionsShare : .6)),
              child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal, reverse: true, child: Row(mainAxisSize: MainAxisSize.min, children: actions)),
            ),
            if (fab != null) Padding(padding: const EdgeInsets.only(left: 8), child: fab),
          ]),
        )),
        if (toolbar != null)
          Container(
            padding: const EdgeInsets.fromLTRB(24, 0, 16, 12),
            decoration: clear ? null : BoxDecoration(border: Border(bottom: BorderSide(color: p.border))),
            child: toolbar,
          ),
        Expanded(child: clear ? TopFade(child: body) : body),
      ])),
    );
  }
}

/// Fades out what scrolls past the top of [child].
class TopFade extends StatelessWidget {
  const TopFade({super.key, required this.child});
  static const height = 14.0;
  final Widget child;
  @override
  Widget build(BuildContext context) => ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (r) => LinearGradient(
            begin: Alignment.topCenter, end: Alignment.bottomCenter, stops: [0, math.min(1, height / math.max(1, r.height))], colors: const [Colors.transparent, Colors.black]).createShader(r),
        child: child,
      );
}

/// iOS large title that shrinks into the bar on scroll.
class _LargeTitle extends StatefulWidget {
  final String title;
  final String? subtitle;
  final List<Widget> actions;
  final Widget? toolbar, fab;
  final Widget body;
  final _Link? link; // in the list header instead (PaneHeader)
  final Widget? leading, search, heading;
  /// In the bar beside the buttons, see [titleInBar].
  final bool inline;
  const _LargeTitle(
      {this.inline = false, this.heading, required this.title, this.subtitle, required this.actions, this.leading, this.toolbar, required this.body, this.fab, this.link, this.search, this.background, this.fadeFrom});
  final Color? background;
  final ValueGetter<double>? fadeFrom;
  @override
  State<_LargeTitle> createState() => _LargeTitleState();
}

class _LargeTitleState extends State<_LargeTitle> {
  var _small = false;
  var _titleHeight = 0.0;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme, link = widget.link;
    final d = Motion.of(Motion.medium);
    final small = Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.titleMedium);
    // The small title shows once scrolled; the large one in the bar fades as it comes.
    Widget fade(Widget child, {bool out = false}) => link == null
        ? AnimatedOpacity(duration: d, opacity: _small != out ? 1 : 0, child: child)
        : ValueListenableBuilder(
            valueListenable: link.scrolled,
            builder: (_, px, child) {
              final f = (px / 40).clamp(0.0, 1.0);
              return Opacity(opacity: out ? 1 - f : f, child: child);
            },
            child: child);
    final bar = NavigationToolbar(
      leading: widget.leading == null ? null : Padding(padding: const EdgeInsets.only(left: Glass.margin), child: widget.leading),
      middle: widget.heading == null ? fade(small) : null,
      trailing: Padding(padding: const EdgeInsets.only(right: Glass.margin), child: barActions(context, widget.actions)),
      middleSpacing: 8,
    );
    return Scaffold(
      backgroundColor: widget.background,
      floatingActionButton: widget.fab == null ? null : UncoveredBottom(child: widget.fab!),
      body: SafeArea(
        bottom: false,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _covered(widget.search, Theme.of(context).scaffoldBackgroundColor, SizedBox(
            height: Glass.bar,
            child: !widget.inline
                ? bar
                : Stack(children: [
                    bar,
                    Positioned(
                      left: 0,
                      top: 0,
                      bottom: 0,
                      right: barActionsWidth(widget.actions) + Glass.margin,
                      child: widget.heading != null
                          ? Padding(padding: const EdgeInsets.only(left: 18 - Pane.headingInset, right: Gaps.min), child: widget.heading)
                          : IgnorePointer(
                        child: fade(
                            out: true,
                            Padding(
                              padding: const EdgeInsets.only(left: 18, right: 12),
                              child: Align(
                                  alignment: AlignmentDirectional.centerStart,
                                  child: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: largeTitleStyle(context))),
                            )),
                      ),
                    ),
                  ]),
          )),
          if (link == null && !widget.inline)
            ClipRect(
              child: AnimatedAlign(
                duration: d,
                curve: Curves.easeOut,
                alignment: Alignment.bottomLeft,
                heightFactor: _small ? 0 : 1,
                child: Measured((h) => _titleHeight = h, largeTitle(context, widget.title, widget.subtitle)),
              ),
            ),
          if (widget.toolbar != null)
            Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 10), child: SizedBox(width: double.infinity, child: widget.toolbar)),
          Expanded(
            child: EdgeFade(
            from: widget.fadeFrom,
            child: link != null
                ? widget.body
                : NotificationListener<ScrollUpdateNotification>(
                    onNotification: (n) {
                      if (n.depth == 0 && n.metrics.axis == Axis.vertical) {
                        // Only if the list still overflows once the title gives back its room, otherwise
                        // it flips between the two states. In the bar the title takes no room of its own.
                        final small = n.metrics.pixels > 12 && (_small || widget.inline || n.metrics.maxScrollExtent > _titleHeight + 24);
                        if (small != _small) setState(() => _small = small);
                      }
                      return false;
                    },
                    child: widget.body,
                  ),
            ),
          ),
        ]),
      ),
    );
  }
}

TextStyle? largeTitleStyle(BuildContext context) =>
    Theme.of(context).textTheme.headlineMedium?.copyWith(fontSize: TextSizes.largeTitle, fontWeight: FontWeight.w700, height: 1.15);

/// Whether a main page's large title fits in the bar beside its buttons, as on Apple's own main
/// pages. Otherwise (long title, large text, a subtitle) it takes its own line below.
bool titleInBar(BuildContext context, String title, String? subtitle, List<Widget> actions) {
  if (subtitle != null) return false;
  final mq = MediaQuery.of(context);
  final t = measureText(context, title, largeTitleStyle(context), maxLines: 1);
  return t.height <= Glass.bar && 18 + t.width + 12 + barActionsWidth(actions) + Glass.margin <= mq.size.width - mq.padding.horizontal;
}

Widget largeTitle(BuildContext context, String title, String? subtitle) {
  final p = Palette(context);
  return Padding(
    padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: largeTitleStyle(context)),
      if (subtitle != null) Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: p.muted)),
    ]),
  );
}

class _PaneScope extends InheritedWidget {
  final String mode, title;
  final String? subtitle;
  const _PaneScope({required this.mode, required this.title, this.subtitle, required super.child});
  static _PaneScope? of(BuildContext c) => c.dependOnInheritedWidgetOfExactType<_PaneScope>();
  @override
  bool updateShouldNotify(_PaneScope old) => old.mode != mode || old.title != title || old.subtitle != subtitle;
}

/// Toolbar a list page puts at the top of its list on touch, so it scrolls away instead of
/// taking half the screen. Pass its key to [Pane.header]. Carries the large title on iOS.
class PaneHeader extends StatefulWidget {
  final Widget child;
  const PaneHeader({required GlobalKey super.key, required this.child});
  @override
  State<PaneHeader> createState() => _PaneHeaderState();
}

class _PaneHeaderState extends State<PaneHeader> {
  var _tools = UniqueKey();
  bool _moved = false;

  @override
  void activate() {
    super.activate();
    _moved = true;
  }

  @override
  Widget build(BuildContext context) {
    final shown = TickerMode.valuesOf(context).enabled;
    // Moved to another list while its page is hidden, it starts over: Flutter's semantics tree would
    // go on looking for it in the list it left.
    if (_moved && !shown) _tools = UniqueKey();
    _moved = false;
    final scope = _PaneScope.of(context);
    final tools = SizedBox(width: double.infinity, child: widget.child);
    return KeyedSubtree(
      key: _tools,
      child: switch (scope?.mode) {
        'ios' => Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
            largeTitle(context, scope!.title, scope.subtitle),
            Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 10), child: tools),
          ]),
        'tablet' => Padding(padding: const EdgeInsets.fromLTRB(24, 6, 24, 10), child: tools),
        _ => Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 10), child: tools),
      },
    );
  }
}

/// Lazy lists drop the header once it's far down, so remember which list it was in.
final _headerList = Expando<ScrollPosition>();

Future<void> revealHeader(GlobalKey header, [FocusNode? focus]) async {
  final d = Motion.of(Motion.slow);
  final c = header.currentContext, list = _headerList[header];
  if (c != null) {
    await Scrollable.ensureVisible(c, duration: d, curve: Curves.easeOut);
  } else if (list != null && list.hasPixels) {
    d == Duration.zero ? list.jumpTo(0) : await list.animateTo(0, duration: d, curve: Curves.easeOut);
  }
  focus?.requestFocus();
}

class _Linked extends StatefulWidget {
  final GlobalKey header;
  final Widget Function(BuildContext, _Link) builder;
  const _Linked({required this.header, required this.builder});
  @override
  State<_Linked> createState() => _LinkedState();
}

class _LinkedState extends State<_Linked> {
  late final _Link link = _Link(_measure);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
  }

  @override
  void dispose() {
    link.scrolled.dispose();
    super.dispose();
  }

  var _later = false;

  // The header is the first item, so the scroll offset is how far it went.
  void _measure() {
    if (!mounted) return;
    // The list resizes while the bars fold and reports this mid-layout, when sizes can't be
    // read yet.
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      if (_later) return;
      _later = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _later = false;
        _measure();
      });
      return;
    }
    final c = widget.header.currentContext;
    if (c == null) {
      // Dropped by a lazy list: far down, unless the list is gone too.
      final list = _headerList[widget.header];
      link.scrolled.value = list != null && list.hasPixels && list.pixels > 0 ? link.extent : 0;
      return;
    }
    final box = c.findRenderObject() as RenderBox?;
    final list = Scrollable.maybeOf(c)?.position;
    _headerList[widget.header] = list;
    if (box == null || !box.hasSize || list == null || !list.hasPixels) {
      link.scrolled.value = 0;
      return;
    }
    link.extent = box.size.height;
    link.scrolled.value = list.pixels.clamp(0.0, box.size.height);
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, link);
}

class _Link {
  final VoidCallback measure;
  _Link(this.measure);
  final scrolled = ValueNotifier<double>(0);
  double extent = 1;

  Widget wrap(Widget body) => NotificationListener<Notification>(
        onNotification: (n) {
          if (n is ScrollNotification || n is ScrollMetricsNotification) measure();
          return false;
        },
        child: body,
      );

  /// Fades [items] in as the header scrolls under the bar; [glassy] grows them in a glass
  /// capsule instead of unrolling them.
  Widget compact(List<Widget> items, {bool glassy = false}) => ValueListenableBuilder<double>(
        valueListenable: scrolled,
        builder: (_, px, _) {
          final f = extent <= 0 ? 0.0 : (px / extent).clamp(0.0, 1.0);
          if (f == 0) return const SizedBox.shrink();
          if (glassy) {
            return Opacity(
              opacity: f,
              child: Transform.scale(scale: .85 + .15 * f, child: IgnorePointer(ignoring: f < .6, child: GlassGroup(items, blur: false))),
            );
          }
          return ClipRect(
            child: Align(
              alignment: Alignment.centerLeft,
              widthFactor: f,
              child: Opacity(opacity: f, child: IgnorePointer(ignoring: f < .6, child: Row(mainAxisSize: MainAxisSize.min, children: items))),
            ),
          );
        },
      );
}

/// Header buttons drop their labels in half-width windows.
class _Narrow extends InheritedWidget {
  final bool value;
  const _Narrow({required this.value, required super.child});
  static bool of(BuildContext c) => c.dependOnInheritedWidgetOfExactType<_Narrow>()?.value ?? false;
  @override
  bool updateShouldNotify(_Narrow old) => old.value != value;
}

/// Scroll progress over the first [_FabFold.span] px, 0 to 1, so the FAB label folds with
/// the finger.
class _FabFold extends StatefulWidget {
  static const span = 72.0;
  final Widget child;
  const _FabFold({required this.child});
  static ValueListenable<double>? of(BuildContext c) => c.dependOnInheritedWidgetOfExactType<_FabFoldScope>()?.notifier;
  @override
  State<_FabFold> createState() => _FabFoldState();
}

class _FabFoldState extends State<_FabFold> {
  final _fold = ValueNotifier(0.0);

  @override
  void dispose() {
    _fold.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => NotificationListener<Notification>(
        onNotification: (n) {
          // Only the page's own vertical list, not nested ones.
          final m = switch (n) {
            ScrollNotification(depth: 0, :final metrics) => metrics,
            ScrollMetricsNotification(depth: 0, :final metrics) => metrics,
            _ => null,
          };
          if (m == null || m.axis != Axis.vertical) return false;
          // A page that scrolls less than the span folds over what it has, so the label never rests half faded.
          final span = math.min(_FabFold.span, m.maxScrollExtent - m.minScrollExtent);
          final v = span <= 0 ? 0.0 : ((m.pixels - m.minScrollExtent) / span).clamp(0.0, 1.0);
          // Offset corrections happen during layout; follow after the frame.
          if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
            SchedulerBinding.instance.addPostFrameCallback((_) {
              if (mounted) _fold.value = v;
            });
          } else {
            _fold.value = v;
          }
          return false;
        },
        child: _FabFoldScope(notifier: _fold, child: widget.child),
      );
}

class _FabFoldScope extends InheritedNotifier<ValueNotifier<double>> {
  const _FabFoldScope({required super.notifier, required super.child});
  @override
  bool updateShouldNotify(_FabFoldScope old) => old.notifier != notifier;
}

/// Labelled button on desktop. On touch a FAB whose label folds away on scroll (`ui.fabFold`).
class PaneButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  const PaneButton(this.icon, this.label, this.onPressed, {super.key});
  @override
  Widget build(BuildContext context) =>
      Watch(on: [for (final k in const ['ui.layout', 'ui.style', 'ui.fabFold']) app.settings.part(k)], builder: (context, _) => _build(context));

  Widget _build(BuildContext context) {
    if (isDesktop(context)) return FilledButton.icon(icon: Icon(icon, size: 18), label: Text(label), onPressed: onPressed);
    final fold = app.settings.b('ui.fabFold') ? _FabFold.of(context) : null;
    Widget fab(double t) => FloatingActionButton.extended(
          tooltip: t > .5 ? label : null,
          icon: Icon(icon),
          extendedIconLabelSpacing: 8 * (1 - t),
          // Square once folded.
          extendedPadding: EdgeInsetsDirectional.only(start: 16, end: 20 - 4 * t),
          label: ClipRect(
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              widthFactor: 1 - t,
              child: Opacity(opacity: (1 - t * 1.6).clamp(0.0, 1.0), child: Text(label)),
            ),
          ),
          onPressed: onPressed,
          shape: iosStyle(context) ? const StadiumBorder() : null,
        );
    if (fold == null) return fab(0);
    return ValueListenableBuilder(valueListenable: fold, builder: (_, t, _) => fab(t));
  }
}

/// Icon and label on desktop, icon only on touch.
class BarAction extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final bool iconOnly;
  const BarAction(this.icon, this.label, this.onPressed, {super.key, this.iconOnly = false});
  @override
  Widget build(BuildContext context) => isDesktop(context) && !iconOnly && !_Narrow.of(context)
      ? Padding(
          padding: const EdgeInsets.only(left: 4),
          child: TextButton.icon(icon: Icon(icon, size: 18), label: Text(label), onPressed: onPressed))
      : IconButton(tooltip: label, icon: Icon(icon, size: isDesktop(context) ? 20 : 23), onPressed: onPressed);
}
