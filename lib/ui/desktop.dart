import 'dart:math' as math;
import 'dart:ui' show ImageFilter, lerpDouble;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/l10n.dart';
import 'tokens.dart';


bool isDesktop(BuildContext c) => switch (app.settings.s('ui.layout')) {
      'desktop' => true,
      'touch' => false,
      _ => defaultTargetPlatform == TargetPlatform.linux ||
          defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.macOS,
    };

bool iosStyle(BuildContext c) =>
    !isDesktop(c) &&
    switch (app.settings.s('ui.style')) {
      'ios' => true,
      'material' => false,
      _ => defaultTargetPlatform == TargetPlatform.iOS,
    };

/// Where a column narrower than its page sits: beside the sidebar on desktop, centered on touch.
Alignment columnAlign(BuildContext c) => isDesktop(c) ? Alignment.topLeft : Alignment.topCenter;

bool isTablet(BuildContext c) => !isDesktop(c) && MediaQuery.sizeOf(c).shortestSide >= 600;

/// Two columns on touch when there's room, unless turned off.
bool touchColumns(BuildContext c, double width, {double min = 700}) =>
    !isDesktop(c) && app.settings.b('ui.columns') && width >= min;

String keyName(LogicalKeyboardKey k) => k.keyLabel == ' ' ? tr('Space') : k.keyLabel;

final _modifiers = {
  LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.controlRight, LogicalKeyboardKey.shiftLeft,
  LogicalKeyboardKey.shiftRight, LogicalKeyboardKey.altLeft, LogicalKeyboardKey.altRight,
  LogicalKeyboardKey.metaLeft, LogicalKeyboardKey.metaRight, LogicalKeyboardKey.altGraph,
};

bool isModifier(LogicalKeyboardKey k) => _modifiers.contains(k);

/// `Ctrl+Shift+B`, `F5`, `D`.
String chordOf(KeyEvent e) {
  final h = HardwareKeyboard.instance;
  return [
    if (h.isControlPressed) tr('Ctrl'),
    if (h.isAltPressed) tr('Alt'),
    if (h.isMetaPressed) tr('Super'),
    if (h.isShiftPressed) tr('Shift'),
    keyName(e.logicalKey),
  ].join('+');
}

bool get typingInField =>
    FocusManager.instance.primaryFocus?.context?.findAncestorStateOfType<EditableTextState>() != null;

/// Window controls from the runner; no-ops where it has none.
class AppWindow {
  static const _c = MethodChannel('hon/window');
  static Future<bool> isFullscreen() async {
    try {
      return await _c.invokeMethod<bool>('isFullscreen') ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  static Future<void> setFullscreen(bool on) async {
    try {
      await _c.invokeMethod<void>('setFullscreen', on);
    } on MissingPluginException {
      return;
    }
  }

  static Future<void> keepAwake(bool on) async {
    try {
      await _c.invokeMethod<void>('keepAwake', on);
    } on MissingPluginException {
      return;
    }
  }

  static Future<void> toggle() async => setFullscreen(!await isFullscreen());
}

class Palette {
  final ColorScheme s;
  Palette(BuildContext c) : s = Theme.of(c).colorScheme;
  Color get sidebar => s.surfaceContainerLow;
  Color get page => s.surface;
  Color get card => s.surfaceContainer;
  Color get raised => s.surfaceContainerHighest;
  Color get border => s.outlineVariant;
  Color get muted => s.onSurfaceVariant;
  BorderSide get side => app.settings.b('theme.borders') ? BorderSide(color: border) : BorderSide.none;
}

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
      this.search});

  String _mode(BuildContext context) {
    if (isDesktop(context)) return 'desktop';
    final top = onBack == null && !hasPageBelow(context);
    if (top && isTablet(context)) return 'tablet';
    if (top && iosStyle(context)) return titleInBar(context, title, subtitle, actions) ? 'ios-inline' : 'ios';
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
        floatingActionButton: fab == null ? null : UncoveredBottom(child: fab!),
        body: SafeArea(
          bottom: false,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _covered(search, Theme.of(context).scaffoldBackgroundColor, Padding(
              padding: const EdgeInsets.fromLTRB(24, 14, 14, 6),
              child: Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
                    if (subtitle != null)
                      Text(subtitle!, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodyMedium?.copyWith(color: p.muted)),
                  ]),
                ),
                if (ios && (link == null || compact.isEmpty)) barActions(context, actions) else ...actions,
              ]),
            )),
            if (toolbar != null) Padding(padding: const EdgeInsets.fromLTRB(24, 4, 24, 10), child: SizedBox(width: double.infinity, child: toolbar)),
            Expanded(child: ios ? EdgeFade(child: body) : body),
          ]),
        ),
      );
    }
    if (ios && onBack == null && !hasPageBelow(context)) {
      // The small title is centered, so the compact icons go on the other side, like iOS.
      return _LargeTitle(
          inline: _mode(context) == 'ios-inline',
          title: title,
          subtitle: subtitle,
          actions: this.actions,
          leading: link == null || compact.isEmpty ? null : link.compact(compact, glassy: true),
          toolbar: toolbar,
          body: body,
          fab: fab,
          link: link,
          search: search);
    }
    if (!isDesktop(context)) {
      // iOS: the back chevron in a glass circle, the actions in a glass capsule.
      final back = onBack != null || (ios && hasPageBelow(context));
      final bar = AppBar(
          leading: !back ? null : glassBack(context, onPressed: onBack) ?? BackButton(onPressed: onBack),
          leadingWidth: ios ? Glass.leadingWidth : null,
          toolbarHeight: ios ? Glass.bar + 4 : null,
          // Apple centres titles whatever the bar holds; Flutter only with fewer than two actions.
          centerTitle: ios ? true : null,
          title: Column(crossAxisAlignment: ios ? CrossAxisAlignment.center : CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
            if (subtitle != null)
              Text(subtitle!, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodySmall?.copyWith(color: p.muted)),
          ]),
          actions: ios ? [barActions(context, actions), const SizedBox(width: Glass.margin)] : [...actions, const SizedBox(width: 4)],
        );
      return Scaffold(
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
          Expanded(child: ios ? EdgeFade(child: body) : body),
        ]),
      );
    }
    final canPop = hasPageBelow(context);
    return Scaffold(
      backgroundColor: p.page,
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _covered(search, p.page, Container(
          constraints: const BoxConstraints(minHeight: 60),
          padding: EdgeInsets.only(left: canPop ? 8 : 24, right: 16),
          decoration: BoxDecoration(border: Border(bottom: toolbar == null ? BorderSide(color: p.border) : BorderSide.none)),
          child: Row(children: [
            if (canPop) ...[
              IconButton(
                  tooltip: tr('Back ({key})', {'key': app.settings.keysFor('app.back').firstOrNull ?? tr('mouse back button')}),
                  icon: const Icon(Icons.arrow_back),
                  onPressed: () => Navigator.of(context).maybePop()),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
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
              constraints: BoxConstraints(maxWidth: width * .6),
              child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal, reverse: true, child: Row(mainAxisSize: MainAxisSize.min, children: actions)),
            ),
            if (fab != null) Padding(padding: const EdgeInsets.only(left: 8), child: fab),
          ]),
        )),
        if (toolbar != null)
          Container(
            padding: const EdgeInsets.fromLTRB(24, 0, 16, 12),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.border))),
            child: toolbar,
          ),
        Expanded(child: body),
      ]),
    );
  }
}

/// iOS large title that shrinks into the bar on scroll.
class _LargeTitle extends StatefulWidget {
  final String title;
  final String? subtitle;
  final List<Widget> actions;
  final Widget? toolbar, fab;
  final Widget body;
  final _Link? link; // in the list header instead (PaneHeader)
  final Widget? leading, search;
  /// In the bar beside the buttons, see [titleInBar].
  final bool inline;
  const _LargeTitle(
      {this.inline = false, required this.title, this.subtitle, required this.actions, this.leading, this.toolbar, required this.body, this.fab, this.link, this.search});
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
      middle: fade(small),
      trailing: Padding(padding: const EdgeInsets.only(right: Glass.margin), child: barActions(context, widget.actions)),
      middleSpacing: 8,
    );
    return Scaffold(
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
                      child: IgnorePointer(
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
            child: link != null
                ? widget.body
                : NotificationListener<ScrollUpdateNotification>(
                    onNotification: (n) {
                      if (n.depth == 0 && n.metrics.axis == Axis.vertical) {
                        // Only if the list still overflows once the title and bars give back their room,
                        // otherwise it flips between the two states.
                        final over = n.metrics.maxScrollExtent + _barsGiven - _barsGained;
                        // In the bar the title takes no room of its own, so nothing flips.
                        final small = n.metrics.pixels > 12 && (_small || widget.inline || over > _titleHeight + 24);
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
  final t = TextPainter(
      text: TextSpan(text: title, style: largeTitleStyle(context)), textScaler: mq.textScaler, textDirection: Directionality.of(context), maxLines: 1)
    ..layout();
  final fits = t.height <= Glass.bar && 18 + t.width + 12 + barActionsWidth(actions) + Glass.margin <= mq.size.width - mq.padding.horizontal;
  t.dispose();
  return fits;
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
class PaneHeader extends StatelessWidget {
  final Widget child;
  const PaneHeader({required GlobalKey super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final scope = _PaneScope.of(context);
    final tools = SizedBox(width: double.infinity, child: child);
    return switch (scope?.mode) {
      'ios' => Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          largeTitle(context, scope!.title, scope.subtitle),
          Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 10), child: tools),
        ]),
      'tablet' => Padding(padding: const EdgeInsets.fromLTRB(24, 6, 24, 10), child: tools),
      _ => Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 10), child: tools),
    };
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
  Widget build(BuildContext context) {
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

class Section extends StatelessWidget {
  final String? title, help;
  final Widget? trailing;
  final List<Widget> children;
  final EdgeInsets margin;
  const Section({super.key, this.title, this.help, this.trailing, required this.children, this.margin = const EdgeInsets.only(bottom: 24)});

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), text = Theme.of(context).textTheme, ios = iosStyle(context);
    // iOS: plain grey heading in line with the rows' text.
    final side = ios ? 16.0 : 4.0;
    return Padding(
      padding: margin,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (title != null)
          Padding(
            padding: EdgeInsets.fromLTRB(side, 0, ios ? 8 : 4, ios ? 6 : 8),
            child: Row(children: [
              Expanded(
                  child: Text(title!,
                      style: ios ? text.bodyMedium?.copyWith(color: p.muted, fontWeight: FontWeight.w500) : text.titleSmall?.copyWith(fontWeight: FontWeight.w700))),
              ?trailing,
            ]),
          ),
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

/// One row of a [Section] card, for sections built row by row in a sliver list.
class SectionRow extends StatelessWidget {
  final bool first, last;
  final Widget child;
  const SectionRow({super.key, required this.first, required this.last, required this.child});

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), round = sectionRadius(context);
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
    if (leading != null) label = Row(children: [leading!, const SizedBox(width: 12), Flexible(child: label)]);
    final tappable = onTap != null || onLongPress != null;
    // A row you can tap is read out by its title, and its own buttons stay apart.
    if (tappable) label = ExcludeSemantics(child: label);
    Widget row = InkWell(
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
                  label,
                  const SizedBox(height: 6),
                  wide ? control : Align(alignment: Alignment.centerRight, child: control),
                ])
              : Row(children: [
                  Expanded(child: label),
                  const SizedBox(width: 16),
                  wide ? SizedBox(width: 300, child: control) : control,
                ]),
        ),
      ),
    );
    if (tappable) row = Semantics(container: true, button: onTap != null, selected: selected, label: title, hint: help.isEmpty ? null : help, child: row);
    return _RowTitle(title, child: row);
  }
}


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
      popUpAnimationStyle: Motion.popup,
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
                                  Text(q.short ?? q.label, maxLines: 2, textAlign: TextAlign.center, overflow: TextOverflow.ellipsis, style: text.labelMedium),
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
                            Text(q.short ?? q.label, maxLines: 2, textAlign: TextAlign.center, overflow: TextOverflow.ellipsis, style: text.labelMedium),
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
                                  Text(q.short ?? q.label, maxLines: 2, textAlign: TextAlign.center, overflow: TextOverflow.ellipsis, style: text.labelMedium),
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

/// Bottom sheet on phones. On tablets a centered card, since a stretched sheet is hard to reach.
Future<T?> showPanel<T>(BuildContext context, {required WidgetBuilder builder, double heightFactor = .94, double maxWidth = 680, bool handle = false}) {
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

bool _toggle(Widget w) => w is AppSwitch || (w is Tooltip && w.child is AppSwitch);

/// About how wide [barActions] is in the iOS style, before it's laid out.
double barActionsWidth(List<Widget> actions) => actions.fold(0.0, (a, w) => a + (_toggle(w) ? 52 + 8 : Glass.control));

/// A page bar's buttons: in one glass capsule in the iOS style, switches beside it as on iOS.
Widget barActions(BuildContext context, List<Widget> actions) {
  if (!iosStyle(context) || actions.isEmpty) return Row(mainAxisSize: MainAxisSize.min, children: actions);
  final buttons = [for (final a in actions) if (!_toggle(a)) a];
  return Row(mainAxisSize: MainAxisSize.min, spacing: 8, children: [
    for (final a in actions) if (_toggle(a)) a,
    if (buttons.isNotEmpty) GlassGroup(buttons, blur: false),
  ]);
}

/// iOS style: an app bar's back chevron in a glass circle (with [Glass.leadingWidth]). Null
/// otherwise, for the platform's own.
Widget? glassBack(BuildContext context, {VoidCallback? onPressed}) =>
    iosStyle(context) ? Center(child: GlassGroup([BackButton(onPressed: onPressed)], blur: false)) : null;

/// The "more" button's icon: ⋯ as Apple draws it in the iOS style, ⋮ otherwise.
IconData moreIcon(BuildContext context) => iosStyle(context) ? Icons.more_horiz : Icons.more_vert;

/// Content fading out as it scrolls under the page bar (iOS's scroll edge effect), once the
/// page has been scrolled.
class EdgeFade extends StatefulWidget {
  final Widget child;
  const EdgeFade({super.key, required this.child});
  @override
  State<EdgeFade> createState() => _EdgeFadeState();
}

class _EdgeFadeState extends State<EdgeFade> {
  var _on = false;

  @override
  Widget build(BuildContext context) {
    final bg = Theme.of(context).scaffoldBackgroundColor;
    return NotificationListener<ScrollUpdateNotification>(
      onNotification: (n) {
        // Lists inside a page view report from one level down; swiping to another page starts over.
        final on = n.metrics.axis == Axis.vertical ? n.metrics.pixels > 0 : false;
        if (on != _on && (n.metrics.axis == Axis.vertical || !on)) setState(() => _on = on);
        return false;
      },
      child: Stack(fit: StackFit.passthrough, children: [
        widget.child,
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: Glass.edgeFade,
          child: IgnorePointer(
            child: AnimatedOpacity(
              duration: Motion.of(Motion.fast),
              opacity: _on ? 1 : 0,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [bg, bg.withValues(alpha: 0)]),
                ),
              ),
            ),
          ),
        ),
      ]),
    );
  }
}

/// A tab bar's indicator as a capsule a little inside the tab, as Apple's scrolling tabs.
class CapsuleIndicator extends Decoration {
  final Color color;
  const CapsuleIndicator(this.color);
  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) => _CapsulePainter(color);
}

class _CapsulePainter extends BoxPainter {
  final Color color;
  _CapsulePainter(this.color);
  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration cfg) {
    final r = (offset & cfg.size!).deflate(Glass.inset * 2);
    canvas.drawRRect(RRect.fromRectAndRadius(r, Radius.circular(r.height / 2)), Paint()..color = color);
  }
}

/// Icon buttons floating on glass, as iOS bar buttons: a circle for one, one capsule for several.
class GlassGroup extends StatelessWidget {
  final List<Widget> children;
  /// Off on an opaque bar: see [glass].
  final bool blur;
  /// Of each button, and the group's height.
  final double size;
  const GlassGroup(this.children, {super.key, this.blur = true, this.size = Glass.control});

  @override
  Widget build(BuildContext context) {
    final one = children.length == 1;
    return glass(
      context,
      one ? const CircleBorder() : const StadiumBorder(),
      height: size,
      width: one ? size : null,
      shadow: .12,
      blur: blur,
      child: Material(
        type: MaterialType.transparency,
        child: IconButtonTheme(
          data: IconButtonThemeData(
            style: IconButton.styleFrom(
              fixedSize: Size.square(size),
              minimumSize: Size.square(size),
              padding: EdgeInsets.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              iconSize: 22,
              foregroundColor: Palette(context).s.onSurface,
            ),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: children),
        ),
      ),
    );
  }
}

/// A button that does the page's main thing (filled accent) or another one (tonal). Capsules in
/// the iOS style, as Apple's prominent and glass buttons.
class AppButton extends StatelessWidget {
  final IconData? icon;
  final String label;
  final VoidCallback? onPressed;
  final bool prominent;
  const AppButton(this.icon, this.label, this.onPressed, {super.key, this.prominent = true});

  @override
  Widget build(BuildContext context) {
    final p = Palette(context);
    final style = !iosStyle(context)
        ? null
        : prominent
            ? FilledButton.styleFrom(
                shape: const StadiumBorder(),
                minimumSize: const Size(Glass.control, Glass.control),
                padding: const EdgeInsets.symmetric(horizontal: 20))
            : FilledButton.styleFrom(
                shape: const StadiumBorder(),
                minimumSize: const Size(Glass.control, Glass.control),
                padding: const EdgeInsets.symmetric(horizontal: 20),
                backgroundColor: p.s.onSurface.withValues(alpha: .08),
                foregroundColor: p.s.onSurface);
    final text = Text(label, maxLines: 1, overflow: TextOverflow.ellipsis);
    if (prominent) {
      return icon == null
          ? FilledButton(style: style, onPressed: onPressed, child: text)
          : FilledButton.icon(style: style, onPressed: onPressed, icon: Icon(icon), label: text);
    }
    return icon == null
        ? FilledButton.tonal(style: style, onPressed: onPressed, child: text)
        : FilledButton.tonalIcon(style: style, onPressed: onPressed, icon: Icon(icon), label: text);
  }
}

/// One of a few views or values. Material's segmented button, or Apple's capsule with a sliding
/// thumb in the iOS style.
class AppSegments<T> extends StatelessWidget {
  final List<(T, String)> segments;
  final T selected;
  final ValueChanged<T> onChanged;
  const AppSegments({super.key, required this.segments, required this.selected, required this.onChanged});

  @override
  Widget build(BuildContext context) => iosStyle(context)
      ? _IosSegments<T>(segments: segments, selected: selected, onChanged: onChanged)
      : SegmentedButton<T>(
          showSelectedIcon: false,
          segments: [for (final (v, l) in segments) ButtonSegment(value: v, label: Text(l))],
          selected: {selected},
          onSelectionChanged: (v) => onChanged(v.first),
        );
}

class _IosSegments<T> extends StatelessWidget {
  final List<(T, String)> segments;
  final T selected;
  final ValueChanged<T> onChanged;
  const _IosSegments({super.key, required this.segments, required this.selected, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), dark = Theme.of(context).brightness == Brightness.dark;
    final style = Theme.of(context).textTheme.labelLarge!;
    final on = style.copyWith(fontWeight: FontWeight.w600, color: p.s.onSurface);
    final off = style.copyWith(fontWeight: FontWeight.w500, color: p.s.onSurface);
    final at = math.max(0, segments.indexWhere((s) => s.$1 == selected));
    return LayoutBuilder(builder: (context, box) {
      // Equal segments, as wide as the longest label when nothing sets the width.
      var width = box.maxWidth;
      if (!width.isFinite) {
        final scaler = MediaQuery.textScalerOf(context);
        final widest = segments.fold(0.0, (w, s) {
          final t = TextPainter(text: TextSpan(text: s.$2, style: on), textScaler: scaler, textDirection: TextDirection.ltr, maxLines: 1)..layout();
          return math.max(w, t.width);
        });
        width = (widest + 32) * segments.length + 2 * Glass.inset;
      }
      final each = (width - 2 * Glass.inset) / segments.length;
      void pick(double dx) {
        final i = ((dx - Glass.inset) / each).floor().clamp(0, segments.length - 1);
        if (i == at) return;
        if (app.settings.b('ui.haptics')) HapticFeedback.selectionClick();
        onChanged(segments[i].$1);
      }

      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        // Each segment is named and tappable for screen readers on its own.
        excludeFromSemantics: true,
        onTapUp: (d) => pick(d.localPosition.dx),
        // The thumb follows a finger sliding along it.
        onHorizontalDragUpdate: (d) => pick(d.localPosition.dx),
        child: Container(
          width: width,
          height: Glass.control,
          decoration: ShapeDecoration(color: p.s.onSurface.withValues(alpha: dark ? .12 : .07), shape: const StadiumBorder()),
          // Only the thumb is inset: the segments under it take the whole height to be touched.
          child: Stack(children: [
            AnimatedPositioned(
              duration: Motion.of(Motion.medium),
              curve: Curves.easeOutCubic,
              left: Glass.inset + at * each,
              top: Glass.inset,
              bottom: Glass.inset,
              width: each,
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  // Apple's dark thumb is a lighter grey than the track, not a surface colour.
                  color: dark ? Color.alphaBlend(p.s.onSurface.withValues(alpha: .2), p.s.surfaceContainerHighest) : p.s.surfaceContainerLowest,
                  shape: const StadiumBorder(),
                  shadows: [BoxShadow(color: Colors.black.withValues(alpha: dark ? .3 : .12), blurRadius: 6, offset: const Offset(0, 2))],
                ),
              ),
            ),
            Row(children: [
              for (final (i, (_, label)) in segments.indexed)
                Expanded(
                  child: Semantics(
                    button: true,
                    selected: i == at,
                    inMutuallyExclusiveGroup: true,
                    onTap: () => onChanged(segments[i].$1),
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: i == at ? on : off),
                      ),
                    ),
                  ),
                ),
            ]),
          ]),
        ),
      );
    });
  }
}

/// Something loading with no end known: Apple's activity indicator in the iOS style, Material's
/// ring otherwise. [size] fits it in a row.
class Spinner extends StatelessWidget {
  final double? size;
  final Color? color;
  const Spinner({super.key, this.size, this.color});

  @override
  Widget build(BuildContext context) {
    final ring = iosStyle(context)
        ? CircularProgressIndicator.adaptive(valueColor: color == null ? null : AlwaysStoppedAnimation(color!))
        : CircularProgressIndicator(color: color, strokeWidth: size == null ? 4 : 2);
    return size == null ? ring : SizedBox.square(dimension: size, child: ring);
  }
}

/// Scrolls sideways on touch, wraps on desktop.
class ChipRow extends StatelessWidget {
  final List<Widget> children;
  const ChipRow(this.children, {super.key});
  @override
  Widget build(BuildContext context) => isDesktop(context)
      ? Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: children)
      : SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          clipBehavior: Clip.none,
          child: Row(spacing: 8, children: children),
        );
}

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

List<MenuAct> layoutActions() => [
      const MenuAct.divider(),
      for (final e in _layouts.entries)
        MenuAct(e.value.$1, () => app.settings.set('grid.layout', e.key), icon: e.value.$2, checked: app.settings.s('grid.layout') == e.key),
    ];

/// Cover layout for one list; empty follows `grid.layout`.
class GridLayout extends InheritedWidget {
  final String layout;
  const GridLayout({super.key, required this.layout, required super.child});

  static String of(BuildContext c) {
    final l = c.dependOnInheritedWidgetOfExactType<GridLayout>()?.layout ?? '';
    return _layouts.containsKey(l) ? l : app.settings.s('grid.layout');
  }

  @override
  bool updateShouldNotify(GridLayout old) => old.layout != layout;
}

/// Layout picker and cover size slider. With [onLayout] the picker only sets [layout] for
/// this list.
class GridTools extends StatelessWidget {
  final String layout;
  final void Function(String)? onLayout;
  const GridTools({super.key, this.layout = '', this.onLayout});

  List<MenuAct> _own() => [
        MenuAct(tr('Same as everywhere ({layout})', {'layout': _layouts[app.settings.s('grid.layout')]!.$1.toLowerCase()}), () => onLayout!(''),
            icon: Icons.settings_outlined, checked: layout.isEmpty),
        const MenuAct.divider(),
        for (final e in _layouts.entries) MenuAct(e.value.$1, () => onLayout!(e.key), icon: e.value.$2, checked: layout == e.key),
      ];

  @override
  Widget build(BuildContext context) {
    final s = app.settings;
    return ListenableBuilder(
      listenable: s,
      builder: (context, _) => Row(mainAxisSize: MainAxisSize.min, children: [
        MenuButton(_layouts[_layouts.containsKey(layout) ? layout : s.s('grid.layout')]!.$2, tr('Layout'),
            () => onLayout == null ? layoutActions().sublist(1) : _own()),
        if (isDesktop(context) && !_Narrow.of(context))
          Tooltip(
            message: tr('Cover size (Ctrl + wheel)'),
            child: SizedBox(
                width: 120,
                child: Slider(value: s.d('grid.width').clamp(90, 420), min: 90, max: 420, onChanged: (v) => s.set('grid.width', v))),
          ),
      ]),
    );
  }
}

void zoomGrid(int d) =>
    app.settings.set('grid.width', (app.settings.d('grid.width') + d * 20).clamp(90.0, 420.0));


/// Ctrl/Shift multi-selection over an ordered list of keys.
class Selection extends ChangeNotifier {
  final keys = <String>{};
  List<String> order = [];
  String? _anchor;
  bool get active => keys.isNotEmpty;

  void toggle(String k) {
    keys.remove(k) || keys.add(k);
    _anchor = k;
    notifyListeners();
  }

  void extendTo(String k) {
    final a = order.indexOf(_anchor ?? k), b = order.indexOf(k);
    if (a < 0 || b < 0) return toggle(k);
    keys.addAll(order.sublist(math.min(a, b), math.max(a, b) + 1));
    notifyListeners();
  }

  void all() {
    keys
      ..clear()
      ..addAll(order);
    notifyListeners();
  }

  void clear() {
    if (keys.isEmpty) return;
    keys.clear();
    _anchor = null;
    notifyListeners();
  }
}

/// Shows [bar] while anything is selected; handles Ctrl+A and Escape.
class SelectionScope extends StatefulWidget {
  final Selection selection;
  final List<Widget> Function(BuildContext) actions;
  final Widget child;
  const SelectionScope({super.key, required this.selection, required this.actions, required this.child});
  @override
  State<SelectionScope> createState() => _SelectionScopeState();
}

class _SelectionScopeState extends State<SelectionScope> {
  bool _on = false;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_key);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_key);
    super.dispose();
  }

  bool _key(KeyEvent e) {
    if (e is! KeyDownEvent || !mounted || !_on || typingInField) return false;
    if (!(ModalRoute.of(context)?.isCurrent ?? true) || !rootIsCurrent) return false;
    if (app.settings.keysFor('app.selectAll').contains(chordOf(e))) {
      widget.selection.all();
      return true;
    }
    if (e.logicalKey == LogicalKeyboardKey.escape && widget.selection.active) {
      widget.selection.clear();
      return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    _on = TickerMode.valuesOf(context).enabled;
    final p = Palette(context);
    final sel = widget.selection, desk = isDesktop(context);
    return ListenableBuilder(
      listenable: sel,
      builder: (context, child) {
        final fg = p.s.onPrimaryContainer;
        final clear = IconButton(tooltip: desk ? tr('Clear (Esc)') : tr('Clear'), icon: Icon(Icons.close, size: desk ? 18 : 23), onPressed: sel.clear);
        return PopScope(
          // Back leaves selection mode first.
          canPop: desk || !sel.active,
          onPopInvokedWithResult: (didPop, _) => didPop || desk ? null : sel.clear(),
          // Laid out bottom up so the bar is painted after the page: lists that draw past their
          // top (the library's, so its tabs stay put in a swipe) went over it.
          child: Column(verticalDirection: VerticalDirection.up, children: [
            Expanded(child: child!),
            if (sel.active)
              Material(
                color: p.s.primaryContainer,
                child: IconTheme.merge(
                  data: IconThemeData(color: desk ? null : fg),
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: desk ? 16 : 4, vertical: 4),
                    child: Row(children: [
                      if (!desk) clear,
                      Text(tr('{n} selected', {'n': sel.keys.length}), style: TextStyle(fontWeight: FontWeight.w600, color: fg)),
                      const SizedBox(width: 12),
                      Expanded(
                        child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal, reverse: !desk, child: Row(children: widget.actions(context))),
                      ),
                      if (desk)
                        TextButton(onPressed: sel.all, child: Text(tr('Select all')))
                      else
                        IconButton(tooltip: tr('Select all'), icon: const Icon(Icons.select_all), onPressed: sel.all),
                      if (desk) clear,
                    ]),
                  ),
                ),
              ),
          ]),
        );
      },
      child: widget.child,
    );
  }
}

/// Bumped when the current section is tapped again; visible lists go to the top.
final topSignal = ValueNotifier<int>(0);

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

/// How far the bottom bars have folded away on touch, 0 to 1. Scrolling drags them; setting
/// [value] slides them all the way.
class BarsState extends ChangeNotifier {
  double _hidden = 0;
  double get hidden => _hidden;

  /// Animating under a moving finger draws frames between touch events and the list stutters.
  bool animated = true;

  /// True only when the bars are fully shown.
  bool get value => _hidden == 0;
  set value(bool shown) => _set(shown ? 0 : 1, true);

  void follow(double hidden) => _set(hidden, false);

  void _set(double h, bool animate) {
    h = h.clamp(0.0, 1.0);
    if (h == _hidden) return;
    _hidden = h;
    animated = animate;
    notifyListeners();
  }
}

final barsShown = BarsState();

/// Safe to call during build; it waits a frame.
void showBars() {
  if (barsShown.value) return;
  if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
    WidgetsBinding.instance.addPostFrameCallback((_) => barsShown.value = true);
  } else {
    barsShown.value = true;
  }
}

/// Opening or leaving a page brings the bars back, or a page too short to scroll could leave
/// them hidden for good. Menus, sheets and dialogs open on the root navigator.
class RootPopups extends NavigatorObserver {
  final _open = <Route<dynamic>>{};
  final count = ValueNotifier(0);

  void _set(Route<dynamic>? r, bool on) {
    if (r is! PopupRoute) return;
    on ? _open.add(r) : _open.remove(r);
    // Routes of a disposed navigator go without a didPop.
    _open.removeWhere((x) => !x.isActive);
    count.value = _open.length;
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => _set(route, true);
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => _set(route, false);
  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) => _set(route, false);
  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    _set(oldRoute, false);
    _set(newRoute, true);
  }
}

final rootPopups = RootPopups();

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
        valueListenable: rootPopups.count,
        builder: (context, open, c) => PopScope(canPop: open == 0 && TickerMode.valuesOf(context).enabled, child: c!),
        child: inner.buildTransitions(route, context, animation, secondaryAnimation, child),
      );
}

class ShowBarsOnNavigation extends NavigatorObserver {
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => showBars();
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => showBars();
  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) => showBars();
  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) => showBars();
}

/// False for pages in background sections. Those stay laid out, and a short page there kept
/// bringing the bars back.
bool onScreen(BuildContext? c) => c != null && c.mounted && TickerMode.valuesOf(c).enabled;

/// Full heights of the hiding bars on screen.
final _barHeights = <_HidingBarState, double>{};

/// Room the hiding bars give the page once gone, and right now. Floating bars give none.
double get _barsGained => _barHeights.entries.where((e) => !e.key.widget.overlay).fold(0.0, (a, e) => a + e.value);
double get _barsGiven => _barHeights.entries
    .where((e) => !e.key.widget.overlay)
    .fold(0.0, (a, e) => a + e.value * (e.key.widget.top ? (barsShown.hidden > 0 ? 1 : 0) : barsShown.hidden));

var _userScrolling = false;

/// Folds the bottom bars with the finger on touch; a scroll that stops halfway settles them.
/// Only where the page still scrolls once they're gone (see [_canFold]).
bool barsFollowScroll(ScrollNotification n) {
  if (!onScreen(n.context) || n.metrics.axis != Axis.vertical || !app.settings.b('ui.hideBars')) return false;
  switch (n) {
    case UserScrollNotification():
      // Includes the fling; scrolls started by the app stay idle.
      _userScrolling = n.direction != ScrollDirection.idle;
    case ScrollEndNotification():
      final h = barsShown.hidden;
      if (h > 0 && h < 1) barsShown.value = h < .5;
    case ScrollUpdateNotification(:final scrollDelta?) when _userScrolling || n.dragDetails != null:
      final bottom = _barHeights.entries.where((e) => !e.key.widget.top).fold(0.0, (a, e) => a + e.value);
      if (bottom <= 0) return false;
      final m = n.metrics;
      if (m.pixels <= m.minScrollExtent) {
        barsShown.follow(0);
      } else if (m.pixels > m.maxScrollExtent && scrollDelta < 0) {
        // Bouncing back from overscroll isn't scrolling up.
      } else if (scrollDelta < 0 || _canFold(m, scrollDelta, bottom)) {
        barsShown.follow(barsShown.hidden + scrollDelta / bottom);
      }
    default:
  }
  return false;
}

/// Each pixel folded also lengthens the view by one, so the page needs room for both or it
/// runs out with the bar half folded.
bool _canFold(ScrollMetrics m, double delta, double bottom) =>
    m.maxScrollExtent + _barsGiven - _barsGained - (m.pixels - delta) >= (1 - barsShown.hidden) * bottom - .5;

/// Slides [child] out of the layout while the bars are hidden.
class HidingBar extends StatefulWidget {
  final Widget child;
  final bool top;

  /// Floats over the page instead of taking room from it (the iOS tab bar).
  final bool overlay;
  const HidingBar({super.key, required this.child, this.top = false, this.overlay = false});
  @override
  State<HidingBar> createState() => _HidingBarState();
}

class _HidingBarState extends State<HidingBar> {
  /// The screen's bottom inset, which a bottom bar covers while it is shown.
  double inset = 0;

  /// Last laid-out height. Back on screen (after the reader) it rebuilds without a relayout,
  /// so start from this.
  double? _height;

  @override
  void dispose() {
    _barHeights.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Background sections don't count.
    if (!TickerMode.valuesOf(context).enabled) {
      _barHeights.remove(this);
    } else if (_height != null) {
      _barHeights[this] = _height!;
    }
    inset = widget.top ? 0 : MediaQuery.viewPaddingOf(context).bottom;
    return ListenableBuilder(
      listenable: Listenable.merge([barsShown, app.settings]),
      builder: (context, child) {
        final s = app.settings, h = barsShown.hidden;
        // A top bar can't follow the finger: the list under it would move twice as fast.
        final factor = !s.b('ui.hideBars') ? 1.0 : (widget.top ? (h == 0 ? 1.0 : 0.0) : 1 - h);
        return ClipRect(
          child: AnimatedAlign(
            duration: widget.top || barsShown.animated ? Motion.of(Motion.medium) : Duration.zero,
            curve: Curves.easeOut,
            alignment: widget.top ? Alignment.bottomCenter : Alignment.topCenter,
            heightFactor: factor,
            child: child,
          ),
        );
      },
      child: Measured((h) {
        _height = h;
        if (mounted && TickerMode.valuesOf(context).enabled) _barHeights[this] = h;
      }, widget.child),
    );
  }
}

/// How far above the bottom floating things must sit: the inset the folding bar leaves
/// uncovered, or the whole of a floating bar. Pages under the bar get no bottom inset of
/// their own.
double get uncoveredBottom {
  final hide = app.settings.b('ui.hideBars') ? barsShown.hidden : 0.0;
  var inset = 0.0, shown = 0.0, over = 0.0;
  for (final MapEntry(key: bar, value: height) in _barHeights.entries) {
    if (bar.widget.top) continue;
    inset = math.max(inset, bar.inset);
    if (bar.widget.overlay) {
      over += height * (1 - hide);
    } else {
      shown += height * (1 - hide);
    }
  }
  return math.max(0.0, inset - shown - over) + over;
}

/// Height of a bar floating over the page (iOS tab bar), left free at the end of lists so their
/// last rows can scroll out from under it. Constant while the bar folds, so lists keep their length.
class BarRoom extends InheritedWidget {
  final double height;
  const BarRoom({super.key, required this.height, required super.child});
  static double of(BuildContext c) => c.dependOnInheritedWidgetOfExactType<BarRoom>()?.height ?? 0;
  @override
  bool updateShouldNotify(BarRoom old) => old.height != height;
}

EdgeInsets withBarRoom(BuildContext c, EdgeInsets e) => e.copyWith(bottom: e.bottom + BarRoom.of(c));

/// Pads [child] by [uncoveredBottom], following the bar as it folds.
class UncoveredBottom extends StatelessWidget {
  final Widget child;
  const UncoveredBottom({super.key, required this.child});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: barsShown,
        builder: (context, child) => AnimatedPadding(
          duration: barsShown.animated ? Motion.of(Motion.medium) : Duration.zero,
          curve: Curves.easeOut,
          padding: EdgeInsets.only(bottom: uncoveredBottom),
          child: child,
        ),
        child: child,
      );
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
