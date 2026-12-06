import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app.dart';


bool isDesktop(BuildContext c) => switch (app.settings.s('ui.layout')) {
      'desktop' => true,
      'touch' => false,
      _ => defaultTargetPlatform == TargetPlatform.linux ||
          defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.macOS,
    };

/// iOS look for the touch layout: Settings › Appearance › Style.
bool iosStyle(BuildContext c) =>
    !isDesktop(c) &&
    switch (app.settings.s('ui.style')) {
      'ios' => true,
      'material' => false,
      _ => defaultTargetPlatform == TargetPlatform.iOS,
    };

bool isTablet(BuildContext c) => !isDesktop(c) && MediaQuery.sizeOf(c).shortestSide >= 600;

/// Touch layout with room for a second column, unless the user turned that off.
bool touchColumns(BuildContext c, double width, {double min = 700}) =>
    !isDesktop(c) && app.settings.b('ui.columns') && width >= min;

String keyName(LogicalKeyboardKey k) => k.keyLabel == ' ' ? 'Space' : k.keyLabel;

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
    if (h.isControlPressed) 'Ctrl',
    if (h.isAltPressed) 'Alt',
    if (h.isMetaPressed) 'Super',
    if (h.isShiftPressed) 'Shift',
    keyName(e.logicalKey),
  ].join('+');
}

bool get typingInField =>
    FocusManager.instance.primaryFocus?.context?.findAncestorStateOfType<EditableTextState>() != null;

/// Native window controls; a no-op where the runner does not provide them.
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

/// Header, optional toolbar and body of one screen, instead of an AppBar.
class Pane extends StatelessWidget {
  final String title;
  final String? subtitle;
  final List<Widget> actions;
  final Widget? toolbar;
  final Widget body;
  final Widget? fab;
  final VoidCallback? onBack; // touch: shows a back arrow
  /// Touch: the key of a [PaneHeader] holding [toolbar] that the page put at the top of
  /// its list, so it scrolls away with the finger; [compact] icons then fade into the bar
  /// as it goes.
  final GlobalKey? header;
  final List<Widget> compact;
  /// A [BarSearch] drawn over the title bar while it is open.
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

  /// Which touch layout this page gets; [PaneHeader] matches it.
  String _mode(BuildContext context) {
    if (isDesktop(context)) return 'desktop';
    final top = onBack == null && !hasPageBelow(context);
    if (top && isTablet(context)) return 'tablet';
    if (top && iosStyle(context)) return 'ios';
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
    final actions = link == null || compact.isEmpty ? this.actions : [link.compact(compact), ...this.actions];
    // Tablets: a large title at the top of a section, as on iPad; pages opened
    // from it keep the compact bar with a back button.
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
                ...actions,
              ]),
            )),
            if (toolbar != null) Padding(padding: const EdgeInsets.fromLTRB(24, 4, 24, 10), child: SizedBox(width: double.infinity, child: toolbar)),
            Expanded(child: body),
          ]),
        ),
      );
    }
    if (iosStyle(context) && onBack == null && !hasPageBelow(context)) {
      // The small title is centered, so the compact icons go on the other side, as iOS bars do.
      return _LargeTitle(
          title: title,
          subtitle: subtitle,
          actions: this.actions,
          leading: link == null || compact.isEmpty ? null : link.compact(compact),
          toolbar: toolbar,
          body: body,
          fab: fab,
          link: link,
          search: search);
    }
    if (!isDesktop(context)) {
      final bar = AppBar(
          leading: onBack == null ? null : BackButton(onPressed: onBack),
          title: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
            if (subtitle != null)
              Text(subtitle!, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodySmall?.copyWith(color: p.muted)),
          ]),
          actions: [...actions, const SizedBox(width: 4)],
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
          Expanded(child: body),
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
                  tooltip: 'Back (${app.settings.keysFor('app.back').firstOrNull ?? 'mouse back button'})',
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

/// iPhone: a large title that shrinks into the bar once the page scrolls, as on iOS.
class _LargeTitle extends StatefulWidget {
  final String title;
  final String? subtitle;
  final List<Widget> actions;
  final Widget? toolbar, fab;
  final Widget body;
  final _Link? link; // the large title is in the list's header instead, see PaneHeader
  final Widget? leading, search;
  const _LargeTitle(
      {required this.title, this.subtitle, required this.actions, this.leading, this.toolbar, required this.body, this.fab, this.link, this.search});
  @override
  State<_LargeTitle> createState() => _LargeTitleState();
}

class _LargeTitleState extends State<_LargeTitle> {
  var _small = false;
  var _titleHeight = 0.0;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme, link = widget.link;
    final d = app.settings.b('theme.animations') ? const Duration(milliseconds: 200) : Duration.zero;
    final small = Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.titleMedium);
    return Scaffold(
      floatingActionButton: widget.fab == null ? null : UncoveredBottom(child: widget.fab!),
      body: SafeArea(
        bottom: false,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _covered(widget.search, Theme.of(context).scaffoldBackgroundColor, SizedBox(
            height: 44,
            // Centered while it fits, otherwise moved or shortened: never under the buttons.
            child: NavigationToolbar(
              leading: widget.leading == null ? null : Padding(padding: const EdgeInsets.only(left: 6), child: widget.leading),
              middle: link == null
                  ? AnimatedOpacity(duration: d, opacity: _small ? 1 : 0, child: small)
                  // In step with the large title going under the bar.
                  : ValueListenableBuilder(
                      valueListenable: link.scrolled, builder: (_, px, child) => Opacity(opacity: (px / 40).clamp(0.0, 1.0), child: child), child: small),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [...widget.actions, const SizedBox(width: 6)]),
              middleSpacing: 8,
            ),
          )),
          if (link == null)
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
            Padding(padding: const EdgeInsets.fromLTRB(16, 2, 16, 10), child: SizedBox(width: double.infinity, child: widget.toolbar)),
          Expanded(
            child: link != null
                ? widget.body
                : NotificationListener<ScrollUpdateNotification>(
                    onNotification: (n) {
                      if (n.depth == 0 && n.metrics.axis == Axis.vertical) {
                        // Only on a list that still scrolls past that point once the title and
                        // the bars have given it their room; else the list fit, went back up, and
                        // the title came back, so a page a little too tall never showed its end.
                        final over = n.metrics.maxScrollExtent + _barsGiven - _barsGained;
                        final small = n.metrics.pixels > 12 && (_small || over > _titleHeight + 24);
                        if (small != _small) setState(() => _small = small);
                      }
                      return false;
                    },
                    child: widget.body,
                  ),
          ),
        ]),
      ),
    );
  }
}

/// iPhone: a section's large title, with its subtitle.
Widget largeTitle(BuildContext context, String title, String? subtitle) {
  final p = Palette(context), text = Theme.of(context).textTheme;
  return Padding(
    padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      Text(title, maxLines: 1, overflow: TextOverflow.ellipsis,
          style: text.headlineMedium?.copyWith(fontSize: 34, fontWeight: FontWeight.w700, height: 1.15)),
      if (subtitle != null) Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodyMedium?.copyWith(color: p.muted)),
    ]),
  );
}

/// What [PaneHeader] needs from the [Pane] around it.
class _PaneScope extends InheritedWidget {
  final String mode, title;
  final String? subtitle;
  const _PaneScope({required this.mode, required this.title, this.subtitle, required super.child});
  static _PaneScope? of(BuildContext c) => c.dependOnInheritedWidgetOfExactType<_PaneScope>();
  @override
  bool updateShouldNotify(_PaneScope old) => old.mode != mode || old.title != title || old.subtitle != subtitle;
}

/// A list page's toolbar on touch screens, put by the page at the top of its list (a
/// [GalleryGrid] or [Feed] header) so it scrolls away with the finger instead of taking
/// half the screen. Give its key to [Pane.header]. On iPhones it carries the large title.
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
          Padding(padding: const EdgeInsets.fromLTRB(16, 2, 16, 10), child: tools),
        ]),
      'tablet' => Padding(padding: const EdgeInsets.fromLTRB(24, 4, 24, 10), child: tools),
      _ => Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 10), child: tools),
    };
  }
}

/// The list each [PaneHeader] was last seen in; a lazy list drops the header far down.
final _headerList = Expando<ScrollPosition>();

/// Scrolls a page's [PaneHeader] back into view, then focuses [focus] (its search box).
Future<void> revealHeader(GlobalKey header, [FocusNode? focus]) async {
  final d = app.settings.b('theme.animations') ? const Duration(milliseconds: 250) : Duration.zero;
  final c = header.currentContext, list = _headerList[header];
  if (c != null) {
    await Scrollable.ensureVisible(c, duration: d, curve: Curves.easeOut);
  } else if (list != null && list.hasPixels) {
    d == Duration.zero ? list.jumpTo(0) : await list.animateTo(0, duration: d, curve: Curves.easeOut);
  }
  focus?.requestFocus();
}

/// Follows how far a page's [PaneHeader] has scrolled under the bar.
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

  // The header is the list's first item, so the list's offset is how far it went.
  void _measure() {
    if (!mounted) return;
    // A list resized while laid out (the bars going) reports from inside layout, where
    // sizes can't be read yet: measure once the frame is done.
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
      // A lazy list dropped it: far down, unless that list is gone too.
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

  /// [items] widen and fade in as the header scrolls under the bar, and are gone at the top.
  Widget compact(List<Widget> items) => ValueListenableBuilder<double>(
        valueListenable: scrolled,
        builder: (_, px, _) {
          final f = extent <= 0 ? 0.0 : (px / extent).clamp(0.0, 1.0);
          if (f == 0) return const SizedBox.shrink();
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

/// Tells header buttons to drop their labels in half-screen windows.
class _Narrow extends InheritedWidget {
  final bool value;
  const _Narrow({required this.value, required super.child});
  static bool of(BuildContext c) => c.dependOnInheritedWidgetOfExactType<_Narrow>()?.value ?? false;
  @override
  bool updateShouldNotify(_Narrow old) => old.value != value;
}

/// How far a page's list has scrolled from its top, as 0 to 1 over the first
/// [_FabFold.span] px, for its [PaneButton] to fold its label away with the finger.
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
          // The page's own list: vertical, and not one nested in it.
          final m = switch (n) {
            ScrollNotification(depth: 0, :final metrics) => metrics,
            ScrollMetricsNotification(depth: 0, :final metrics) => metrics,
            _ => null,
          };
          if (m == null || m.axis != Axis.vertical) return false;
          final v = ((m.pixels - m.minScrollExtent) / _FabFold.span).clamp(0.0, 1.0);
          // A resized page corrects its offset during layout: the button follows after the frame.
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

/// Main button of a screen: labelled button on desktop, FAB on touch. The FAB's label
/// folds away as the page scrolls down (`ui.fabFold`) and comes back at the top.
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
          // Folded, it is as wide as it is tall.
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

/// Secondary action: icon with label on desktop, icon only on touch.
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

/// Switch sized for a mouse on desktop.
class AppSwitch extends StatelessWidget {
  final bool value;
  final ValueChanged<bool>? onChanged;
  const AppSwitch({super.key, required this.value, this.onChanged});
  @override
  Widget build(BuildContext context) => isDesktop(context)
      ? SizedBox(
          width: 42, height: 28,
          child: FittedBox(child: Switch(value: value, onChanged: onChanged, materialTapTargetSize: MaterialTapTargetSize.shrinkWrap)))
      : Switch.adaptive(value: value, onChanged: onChanged, activeTrackColor: Theme.of(context).colorScheme.primary);
}

class Section extends StatelessWidget {
  final String? title, help;
  final Widget? trailing;
  final List<Widget> children;
  final EdgeInsets margin;
  const Section({super.key, this.title, this.help, this.trailing, required this.children, this.margin = const EdgeInsets.only(bottom: 24)});

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), text = Theme.of(context).textTheme;
    return Padding(
      padding: margin,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (title != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
            child: Row(children: [
              Expanded(child: Text(title!, style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700))),
              ?trailing,
            ]),
          ),
        if (help != null)
          Padding(padding: const EdgeInsets.fromLTRB(4, 0, 4, 8), child: Text(help!, style: text.bodySmall?.copyWith(color: p.muted))),
        Material(
          color: p.card,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10), side: p.side),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (final (i, c) in children.indexed) ...[
              if (i > 0) Divider(height: 1, thickness: 1, color: p.border.withValues(alpha: .6)),
              c,
            ],
          ]),
        ),
      ]),
    );
  }
}

/// One row of a [Section]-looking card, for sections built row by row in a sliver list.
class SectionRow extends StatelessWidget {
  final bool first, last;
  final Widget child;
  const SectionRow({super.key, required this.first, required this.last, required this.child});

  @override
  Widget build(BuildContext context) {
    final p = Palette(context);
    const r = Radius.circular(10);
    final radius = BorderRadius.vertical(top: first ? r : Radius.zero, bottom: last ? r : Radius.zero);
    return ClipRect(
      child: Stack(children: [
        // The card's outline, cut to this row: middle rows only show its sides.
        Positioned(
          left: 0,
          right: 0,
          top: first ? 0 : -12,
          bottom: last ? 0 : -12,
          child: DecoratedBox(
              decoration: ShapeDecoration(color: p.card, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10), side: p.side))),
        ),
        ClipRRect(
          borderRadius: radius,
          child: Material(
            type: MaterialType.transparency,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (!first) Divider(height: 1, thickness: 1, color: p.border.withValues(alpha: .6)),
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
  const FieldRow({super.key, required this.title, this.help = '', required this.control, this.onTap, this.wide = false, this.small = false, this.leading});

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), text = Theme.of(context).textTheme;
    Widget label = Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      Text(title, style: text.bodyMedium?.copyWith(fontWeight: FontWeight.w500)),
      if (help.isNotEmpty)
        Padding(padding: const EdgeInsets.only(top: 2), child: Text(help, style: text.bodySmall?.copyWith(color: p.muted))),
    ]);
    if (leading != null) label = Row(children: [leading!, const SizedBox(width: 12), Flexible(child: label)]);
    return InkWell(
      onTap: onTap,
      child: Padding(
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
  }
}


class MenuAct {
  final IconData? icon;
  final String label, hint;
  final VoidCallback? run;
  final bool divider, danger, header, checked;

  /// Touch: shown as a button at the top of the sheet.
  final bool quick;
  const MenuAct(this.label, this.run, {this.icon, this.hint = '', this.danger = false, this.checked = false, this.quick = false})
      : divider = false,
        header = false;
  const MenuAct.divider()
      : label = '', run = null, icon = null, hint = '', divider = true, danger = false, header = false, checked = false, quick = false;
  const MenuAct.header(this.label)
      : run = null, icon = null, hint = '', divider = false, danger = false, header = true, checked = false, quick = false;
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

/// Context menu at the pointer on desktop, bottom sheet on touch. [top] heads
/// the sheet instead of the first header.
Future<void> showActions(BuildContext context, List<MenuAct> items, {Offset? at, Widget? top}) async {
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
  // Tablets, and iPhones like iOS context menus: next to what was touched.
  if (isTablet(context) || iosStyle(context)) {
    final a = await _popover(context, at, top, quick, rows);
    a?.run?.call();
    return;
  }
  final a = await showModalBottomSheet<MenuAct>(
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
          // Not primary: a primary list always scrolls, so it took every drag and only the handle closed the sheet.
          child: ListView(primary: false, shrinkWrap: true, padding: const EdgeInsets.only(bottom: 8), children: [
            if (top != null) Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 12), child: top),
            if (quick.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                child: Row(children: [
                  for (final q in quick)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Material(
                          color: p.s.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(14),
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
                                  Text(q.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.labelMedium),
                                ]),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ]),
              ),
            for (final i in rows)
              if (i.divider)
                Divider(height: 13, color: p.border.withValues(alpha: .6))
              else if (i.header)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                  child: Text(i.label, maxLines: 2, overflow: TextOverflow.ellipsis, style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                )
              else
                ListTile(
                  minTileHeight: 50,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                  leading: i.icon == null ? null : Icon(i.icon, color: i.danger ? p.s.error : p.muted),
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

/// Tablets and the iOS style: a menu that grows out of what was touched, like an
/// iOS context menu, instead of a sheet from the bottom. [context] must be that
/// control's (or [at] the touch), not the page's.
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
  final animate = app.settings.b('theme.animations');
  return showGeneralDialog<MenuAct>(
    context: context,
    useRootNavigator: true,
    barrierDismissible: true,
    barrierLabel: 'Close menu',
    barrierColor: Colors.black38,
    transitionDuration: animate ? const Duration(milliseconds: 200) : Duration.zero,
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
      final card = Material(
        color: p.s.surfaceContainerHigh,
        elevation: 14,
        shadowColor: Colors.black54,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          width: math.min(300, MediaQuery.sizeOf(c).width - 24),
          child: SingleChildScrollView(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
              if (top != null) Padding(padding: const EdgeInsets.all(14), child: top),
              if (quick.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                  child: Row(children: [
                    for (final q in quick)
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 3),
                          child: Material(
                            color: p.s.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(10),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              onTap: q.run == null ? null : () => Navigator.pop(c, q),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(vertical: 10),
                                child: Column(children: [
                                  Icon(q.icon, size: 21, color: p.s.primary),
                                  const SizedBox(height: 4),
                                  Text(q.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.labelMedium),
                                ]),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ]),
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

/// Whether the page at [context] has one below it to go back to. Not `Navigator.canPop`: that is
/// also true for a page seen behind another being swiped away, which then grew a back arrow.
bool hasPageBelow(BuildContext context) => ModalRoute.of(context)?.impliesAppBarDismissal ?? false;

/// Phones: a sheet from the bottom. Tablets: a centered card, like an iPadOS
/// form sheet, since a bottom sheet stretched over a large screen is hard to reach.
Future<T?> showPanel<T>(BuildContext context, {required WidgetBuilder builder, double heightFactor = .94, double maxWidth = 680, bool handle = false}) {
  if (isTablet(context)) {
    return showDialog<T>(
      context: context,
      useRootNavigator: true,
      builder: (c) => Dialog(
        clipBehavior: Clip.antiAlias,
        insetPadding: const EdgeInsets.all(32),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: math.min(maxWidth, 620), maxHeight: math.min(MediaQuery.sizeOf(c).height * .86, 820)),
          child: builder(c),
        ),
      ),
    );
  }
  return showModalBottomSheet<T>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: handle,
    constraints: BoxConstraints(maxWidth: maxWidth),
    builder: (c) => FractionallySizedBox(heightFactor: heightFactor, child: builder(c)),
  );
}

/// Button that opens [items] right below itself.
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

/// Rounded toolbar button of the touch interface.
class PillButton extends StatelessWidget {
  final IconData? icon;
  final String label;
  final String? tooltip;
  final VoidCallback? onPressed;
  final bool on, menu;
  const PillButton(this.icon, this.label, this.onPressed, {super.key, this.tooltip, this.on = false, this.menu = true});
  @override
  Widget build(BuildContext context) {
    final p = Palette(context), fg = on ? p.s.onPrimaryContainer : p.s.onSurface;
    return Tooltip(
      message: tooltip ?? label,
      child: Material(
        color: on ? p.s.primaryContainer : p.s.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPressed,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 40),
            child: Padding(
              padding: EdgeInsets.only(left: 12, right: menu ? 6 : 12),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                if (icon != null) ...[Icon(icon, size: 18, color: on ? fg : p.muted), const SizedBox(width: 8)],
                Text(label, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: fg)),
                if (menu) Icon(Icons.arrow_drop_down, size: 20, color: on ? fg : p.muted),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// Chips on one line that scrolls sideways on touch, wrapping on desktop.
class ChipRow extends StatelessWidget {
  final List<Widget> children;
  const ChipRow(this.children, {super.key});
  @override
  Widget build(BuildContext context) => isDesktop(context)
      ? Wrap(spacing: 6, runSpacing: 6, children: children)
      : SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          clipBehavior: Clip.none,
          child: Row(spacing: 8, children: children),
        );
}

Widget _covered(Widget? search, Color color, Widget bar) =>
    search == null ? bar : Stack(children: [bar, Positioned.fill(child: _BarColor(color: color, child: search))]);

/// The bar's color, so a [BarSearch] hides what it grows over.
class _BarColor extends InheritedWidget {
  final Color color;
  const _BarColor({required this.color, required super.child});
  @override
  bool updateShouldNotify(_BarColor old) => old.color != color;
}

/// A search field that grows out of its icon ([from]) over the whole title bar of a [Pane]
/// and shrinks back into it. A tap elsewhere, Escape or back closes it while it is empty;
/// with text it only lets go of the keyboard, so the results keep showing what they match.
class BarSearch extends StatefulWidget {
  final String hint;
  final TextEditingController controller;
  final FocusNode focus;
  final GlobalKey? from;
  final ValueChanged<String> onChanged;
  final VoidCallback onClosed; // once shrunk away; the text is cleared by then
  const BarSearch(this.hint,
      {super.key, required this.controller, required this.focus, this.from, required this.onChanged, required this.onClosed});
  @override
  State<BarSearch> createState() => BarSearchState();
}

class BarSearchState extends State<BarSearch> with SingleTickerProviderStateMixin {
  late final _grow = AnimationController(
      vsync: this, duration: app.settings.b('theme.animations') ? const Duration(milliseconds: 220) : Duration.zero);
  late final _curve = CurvedAnimation(parent: _grow, curve: Curves.easeOutCubic);
  Rect? _icon; // where [BarSearch.from] sits in this box
  var _closing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final me = context.findRenderObject() as RenderBox?, icon = widget.from?.currentContext?.findRenderObject() as RenderBox?;
      if (me != null && icon != null && icon.attached && icon.hasSize) {
        setState(() => _icon = MatrixUtils.transformRect(icon.getTransformTo(me), Offset.zero & icon.size));
      }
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

  /// Clears the text and shrinks back into the icon.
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
            suffix: IconButton(tooltip: 'Close search', icon: const Icon(Icons.close, size: 18), onPressed: close)),
      ),
    );
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (done, _) => done ? null : close(),
      child: LayoutBuilder(builder: (_, box) {
        final w = box.maxWidth, side = isDesktop(context) ? 16.0 : 12.0;
        final icon = _icon ?? Rect.fromLTWH(w - 56, 0, 40, box.maxHeight);
        return AnimatedBuilder(
          animation: _curve,
          builder: (_, child) {
            final t = _curve.value;
            return Stack(children: [
              Positioned(
                left: lerpDouble(icon.left, 0, t),
                right: lerpDouble(w - icon.right, 0, t),
                top: 0,
                bottom: 0,
                child: ColoredBox(color: color, child: Opacity(opacity: t.clamp(0, 1), child: child)),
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

const _layouts = {
  'cover': ('Cover and title', Icons.grid_view), 'overlay': ('Title over cover', Icons.photo),
  'bare': ('Cover only', Icons.apps), 'list': ('Detailed list', Icons.view_list),
};

/// Cover layouts: key to name and icon.
const gridLayouts = _layouts;

List<MenuAct> layoutActions() => [
      const MenuAct.divider(),
      for (final e in _layouts.entries)
        MenuAct(e.value.$1, () => app.settings.set('grid.layout', e.key), icon: e.value.$2, checked: app.settings.s('grid.layout') == e.key),
    ];

/// A layout for one list's covers instead of the app's `grid.layout`; empty follows the app.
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

/// Layout picker and cover-size slider, for every screen with a grid. With [onLayout], the
/// picker sets [layout] for that list only.
class GridTools extends StatelessWidget {
  final String layout;
  final void Function(String)? onLayout;
  const GridTools({super.key, this.layout = '', this.onLayout});

  List<MenuAct> _own() => [
        MenuAct('Same as everywhere (${_layouts[app.settings.s('grid.layout')]!.$1.toLowerCase()})', () => onLayout!(''),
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
        MenuButton(_layouts[_layouts.containsKey(layout) ? layout : s.s('grid.layout')]!.$2, 'Layout',
            () => onLayout == null ? layoutActions().sublist(1) : _own()),
        if (isDesktop(context) && !_Narrow.of(context))
          Tooltip(
            message: 'Cover size (Ctrl + wheel)',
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

/// Shows [bar] while something is selected and handles Ctrl+A / Escape.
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
        final clear = IconButton(tooltip: desk ? 'Clear (Esc)' : 'Clear', icon: Icon(Icons.close, size: desk ? 18 : 23), onPressed: sel.clear);
        return PopScope(
          // Back leaves selection mode first.
          canPop: desk || !sel.active,
          onPopInvokedWithResult: (didPop, _) => didPop || desk ? null : sel.clear(),
          child: Column(children: [
            if (sel.active)
              Material(
                color: p.s.primaryContainer,
                child: IconTheme.merge(
                  data: IconThemeData(color: desk ? null : fg),
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: desk ? 16 : 4, vertical: 4),
                    child: Row(children: [
                      if (!desk) clear,
                      Text('${sel.keys.length} selected', style: TextStyle(fontWeight: FontWeight.w600, color: fg)),
                      const SizedBox(width: 12),
                      Expanded(
                        child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal, reverse: !desk, child: Row(children: widget.actions(context))),
                      ),
                      if (desk)
                        TextButton(onPressed: sel.all, child: const Text('Select all'))
                      else
                        IconButton(tooltip: 'Select all', icon: const Icon(Icons.select_all), onPressed: sel.all),
                      if (desk) clear,
                    ]),
                  ),
                ),
              ),
            Expanded(child: child!),
          ]),
        );
      },
      child: widget.child,
    );
  }
}

/// Bumped when the current section is tapped again; visible lists go to the top.
final topSignal = ValueNotifier<int>(0);

/// A [LayoutBuilder] for layouts that only depend on the width. A page's height changes
/// every frame while the bars fold away, and a LayoutBuilder rebuilt the whole page each time.
class WidthBuilder extends StatelessWidget {
  final Widget Function(BuildContext context, double width) builder;
  const WidthBuilder({super.key, required this.builder});
  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (_, box) => _ByWidth(box.maxWidth, builder));
}

/// [WidthBuilder] for slivers: a SliverLayoutBuilder runs on every scroll frame, since the
/// scroll offset is part of its constraints.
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

  // The same widget back tells Flutter nothing below changed.
  @override
  Widget build(BuildContext context) => _built ??= widget.builder(context, widget.width);
}

/// Touch: how far the bottom bars have folded away, 0 to 1. Scrolling moves them with the
/// finger; setting [value] slides them fully in or out on their own.
class BarsState extends ChangeNotifier {
  double _hidden = 0;
  double get hidden => _hidden;

  /// Whether the last change should animate. A bar animating under a moving finger draws
  /// frames between touch events, and the list visibly stalls on those.
  bool animated = true;

  /// True only when the bars are all the way in.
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

/// Brings the bars back. Safe to call while building, when it waits a frame.
void showBars() {
  if (barsShown.value) return;
  if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
    WidgetsBinding.instance.addPostFrameCallback((_) => barsShown.value = true);
  } else {
    barsShown.value = true;
  }
}

/// Opening or leaving a page brings the bars back; otherwise a page too short
/// to scroll would leave them hidden with no way to get them back.
/// Menus, sheets and dialogs open on the root navigator.
class RootPopups extends NavigatorObserver {
  final _open = <Route<dynamic>>{};
  final count = ValueNotifier(0);

  void _set(Route<dynamic>? r, bool on) {
    if (r is! PopupRoute) return;
    on ? _open.add(r) : _open.remove(r);
    // A navigator that went away takes its routes without saying so.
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

/// [inner], except that a page refuses Back while a menu or sheet is open over it, or while
/// it is off screen (under the reader, or in a hidden section).
/// Android's back swipe goes to the page transition of the top page of every navigator,
/// which can't see what the root navigator shows over it: a section page went back under an
/// open menu, and a series' page went back together with the reader over it. Refusing it lets
/// Back fall through to the root navigator.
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

/// False for a page in a section kept in the background. Sections stay laid out there, so a
/// short page left open in one (Settings › Navigation, say) kept bringing the bars back.
bool onScreen(BuildContext? c) => c != null && c.mounted && TickerMode.valuesOf(c).enabled;

/// Full heights of the hiding bars on screen: what a page gains when they go.
final _barHeights = <_HidingBarState, double>{};

/// What all the hiding bars give a page when they're gone, and what they give it now.
// A bar floating over the page gives it no room as it folds.
double get _barsGained => _barHeights.entries.where((e) => !e.key.widget.overlay).fold(0.0, (a, e) => a + e.value);
double get _barsGiven => _barHeights.entries
    .where((e) => !e.key.widget.overlay)
    .fold(0.0, (a, e) => a + e.value * (e.key.widget.top ? (barsShown.hidden > 0 ? 1 : 0) : barsShown.hidden));

var _userScrolling = false;

/// Touch: the bottom bars fold away as the finger scrolls down and come back as it scrolls
/// up, in step with the list; a scroll that stops halfway settles them. Only on a page that
/// still scrolls once they're gone: hiding them on one just a little too tall let it fit,
/// which brought them back, so its end could never be reached.
bool barsFollowScroll(ScrollNotification n) {
  if (!onScreen(n.context) || n.metrics.axis != Axis.vertical || !app.settings.b('ui.hideBars')) return false;
  switch (n) {
    case UserScrollNotification():
      // Covers the fling after the finger lifts; a scroll the app starts stays idle.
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
        // Springing back from past the end isn't scrolling up.
      } else if (scrollDelta < 0 || _canFold(m, scrollDelta, bottom)) {
        barsShown.follow(barsShown.hidden + scrollDelta / bottom);
      }
    default:
  }
  return false;
}

/// Whether the list still scrolls far enough, once the bars are gone, to fold what's left of
/// them. Each pixel folded also lengthens the view, so a page with less than twice the bar to
/// scroll ran out with the bar half folded under the finger.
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

  /// Its last laid-out height. Coming back on screen (after the reader, say) rebuilds the bar
  /// without always laying it out again, so it counts again from this.
  double? _height;

  @override
  void dispose() {
    _barHeights.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // A section kept in the background doesn't count.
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
            duration: s.b('theme.animations') && (widget.top || barsShown.animated) ? const Duration(milliseconds: 180) : Duration.zero,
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

/// How far up from the bottom of a page something floating there must sit: the screen's
/// bottom inset (Android's gesture pill, the iPhone's home indicator) that the bottom bar
/// leaves uncovered as it folds away, or all of a bar that floats over the page. A page under
/// the bar gets no bottom inset of its own, since the bar was meant to cover it.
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

/// The height of a bar floating over the bottom of the page (the iOS tab bar), which a page's
/// list leaves free at its end so its last rows can scroll out from under it. It stays the
/// same while the bar folds, so lists don't change length as it goes.
class BarRoom extends InheritedWidget {
  final double height;
  const BarRoom({super.key, required this.height, required super.child});
  static double of(BuildContext c) => c.dependOnInheritedWidgetOfExactType<BarRoom>()?.height ?? 0;
  @override
  bool updateShouldNotify(BarRoom old) => old.height != height;
}

/// [e] with [BarRoom] added at the bottom.
EdgeInsets withBarRoom(BuildContext c, EdgeInsets e) => e.copyWith(bottom: e.bottom + BarRoom.of(c));

/// Pads [child] by [uncoveredBottom], following the bar as it folds: for buttons that float
/// at the bottom of a page.
class UncoveredBottom extends StatelessWidget {
  final Widget child;
  const UncoveredBottom({super.key, required this.child});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: barsShown,
        builder: (context, child) => AnimatedPadding(
          duration: app.settings.b('theme.animations') && barsShown.animated ? const Duration(milliseconds: 180) : Duration.zero,
          curve: Curves.easeOut,
          padding: EdgeInsets.only(bottom: uncoveredBottom),
          child: child,
        ),
        child: child,
      );
}

/// Reports its child's laid-out height, which stays whole while the bar is folded away.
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
