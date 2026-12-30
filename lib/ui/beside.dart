import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/l10n.dart';
import 'gallery_card.dart' show blurredCover;
import 'kit/kit.dart';
import 'tokens.dart';
import 'widgets.dart' show CoverSettled, Watch;

/// The title a wide desktop page shows beside its list. Cards tell it what's clicked and follow it
/// for their outline, like a [Selection].
class Pick extends ChangeNotifier {
  Pick({this.onClick});

  /// Any title was clicked, also the one shown already.
  final VoidCallback? onClick;

  String? _wanted, _key;
  Object? _item;
  String? get key => _key;

  /// What the list gave with [key].
  Object? get item => _item;

  /// Whether the user picked it, rather than it being the list's first: only then is its site asked
  /// for the rest of it.
  bool get asked => _key != null && _wanted == _key;

  /// Blurred by the user's filters, and clicked to be shown.
  final revealed = <String>{};

  Timer? _once;
  String? _last;
  bool _closed = false;

  void show(String key, [Object? item]) {
    if (key == _key && asked) return;
    _wanted = _key = key;
    _item = item;
    notifyListeners();
  }

  void reveal(String key) {
    if (revealed.add(key)) notifyListeners();
  }

  /// Shows [key]; true for the second click of a double one.
  bool click(String key, [Object? item]) {
    onClick?.call();
    final twice = _last == key && (_once?.isActive ?? false);
    _once?.cancel();
    _last = key;
    _once = twice ? null : Timer(kDoubleTapTimeout, () {});
    final shown = key == _key && asked;
    show(key, item);
    if (shown) notifyListeners();
    return twice;
  }

  /// Which of [rows] is shown: the one picked while it's there, else [first], else the first of
  /// them.
  T? of<T>(List<T> rows, String Function(T) keyOf, {T? first}) {
    final at = (_wanted == null ? null : rows.where((r) => keyOf(r) == _wanted).firstOrNull) ?? first ?? rows.firstOrNull;
    _set(at == null ? null : keyOf(at), null);
    return at;
  }

  /// Shows [item] until the user picks one.
  void offer(String key, Object item) {
    if (!asked) _set(key, item);
  }

  /// The title shown goes by [key] from now on.
  void follow(String key, Object item) {
    if (_wanted == _key) _wanted = key;
    _set(key, item);
  }

  /// Called while building, so the cards hear of it after the frame.
  void _set(String? key, Object? item) {
    if (key == _key) return;
    _key = key;
    _item = item;
    WidgetsBinding.instance.addPostFrameCallback((_) => _closed ? null : notifyListeners());
  }

  @override
  void dispose() {
    _closed = true;
    _once?.cancel();
    super.dispose();
  }
}

/// What [Beside] shows of the picked title: its [cover], drawn as wide as it's given, and its
/// [panel].
class Picked {
  const Picked({required this.key, required this.cover, required this.panel});
  final String key;
  final Widget Function(double width) cover;
  final Widget panel;
}

/// A desktop page with the picked title beside it, both over that title's cover, blurred.
class Beside extends StatelessWidget {
  const Beside({super.key, required this.follow, required this.shown, this.on = true, this.instead, required this.child});

  /// What [shown] changes with.
  final Listenable follow;
  final Picked? Function(BuildContext context) shown;

  /// Off, it's only [child], whose state stays when that changes.
  final bool on;

  /// In the title's place.
  final Widget? instead;
  final Widget child;

  static bool fits(double width) => width >= 960;

  /// The title's own width, of a page [width] wide.
  static double panelOf(double width) => math.min((width * .32).clamp(330.0, 400.0), width / 2);

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, box) => ListenableBuilder(
          listenable: follow,
          child: child,
          builder: (context, child) {
            final p = Palette(context), at = on ? shown(context) : null;
            final panel = !on ? null : instead ?? at?.panel;
            return ColoredBox(
              color: p.page,
              child: Stack(children: [
                if (at != null) Positioned(left: 0, right: 0, top: 0, height: math.min(box.maxHeight, 520), child: _Backdrop(at)),
                Row(children: [
                  Expanded(child: child!),
                  if (on)
                    Container(
                      width: panelOf(box.maxWidth),
                      decoration: panel == null
                          ? null
                          : BoxDecoration(color: p.card.withValues(alpha: .45), border: BorderDirectional(start: BorderSide(color: p.border))),
                      child: panel == null ? null : SafeArea(left: false, right: false, bottom: false, child: panel),
                    ),
                ]),
              ]),
            );
          },
        ),
      );
}

/// The picked title's cover, blurred. Another title's comes in over the one before, once it has
/// something to show.
class _Backdrop extends StatefulWidget {
  const _Backdrop(this.at);
  final Picked at;
  @override
  State<_Backdrop> createState() => _BackdropState();
}

class _Layer {
  _Layer(this.at, TickerProvider vsync) : shown = AnimationController(vsync: vsync);
  final key = GlobalKey();
  Picked at;
  final AnimationController shown;
}

class _BackdropState extends State<_Backdrop> with TickerProviderStateMixin {
  /// The last is the picked title's; each hides those before it once it's all there.
  late final _layers = [_Layer(widget.at, this)];

  @override
  void didUpdateWidget(_Backdrop old) {
    super.didUpdateWidget(old);
    if (_layers.last.at.key != widget.at.key) {
      _drop(_layers.where((l) => l.shown.value == 0).toList());
      if (_layers.lastOrNull?.at.key != widget.at.key) _layers.add(_Layer(widget.at, this));
    }
    _layers.last.at = widget.at;
  }

  void _drop(List<_Layer> gone) {
    for (final l in gone) {
      _layers.remove(l);
      l.shown.dispose();
    }
  }

  void _show(_Layer l) {
    if (!_layers.contains(l) || l.shown.value > 0 || l.shown.isAnimating) return;
    l.shown.duration = Motion.of(Motion.slow);
    l.shown.forward().then((_) {
      if (mounted && _layers.contains(l)) setState(() => _drop(_layers.sublist(0, _layers.indexOf(l))));
    });
  }

  @override
  void dispose() {
    _drop([..._layers]);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Watch(on: [app.settings.part('grid.aspect')], builder: (context, _) => _build(context));

  Widget _build(BuildContext context) {
    final p = Palette(context);
    // The size the title's panel draws it at, so it's the same picture and here as soon; the blur
    // hides what a larger one would add.
    const width = PickedHead.coverWidth;
    final small = Size(width, width / app.settings.d('grid.aspect'));
    return ExcludeSemantics(
      child: RepaintBoundary(
        child: ClipRect(
          child: Stack(fit: StackFit.expand, children: [
            UnderFade(
              child: Transform.scale(
                scale: 1.25,
                child: ImageFiltered(
                  imageFilter: ImageFilter.blur(sigmaX: 36, sigmaY: 36, tileMode: TileMode.decal),
                  child: Stack(fit: StackFit.expand, children: [
                    for (final l in _layers)
                      NotificationListener<CoverSettled>(
                        key: l.key,
                        onNotification: (_) {
                          _show(l);
                          return true;
                        },
                        child: FadeTransition(
                          opacity: l.shown,
                          child: FittedBox(fit: BoxFit.cover, clipBehavior: Clip.hardEdge, child: SizedBox.fromSize(size: small, child: l.at.cover(width))),
                        ),
                      ),
                  ]),
                ),
              ),
            ),
            ColoredBox(color: p.page.withValues(alpha: .66)),
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: const [.3, .8, 1],
                    colors: [p.page.withValues(alpha: 0), p.page.withValues(alpha: .82), p.page]),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

/// The top of a picked title: its cover, name, who made it and a few facts, then what to do with
/// it.
class PickedHead extends StatelessWidget {
  const PickedHead(
      {super.key,
      required this.cover,
      required this.name,
      this.blurred = false,
      this.by = const [],
      this.facts = const [],
      required this.onCover,
      this.onMenu,
      required this.main,
      this.buttons = const []});

  /// [coverWidth] wide.
  final Widget cover;
  final String name;

  /// By the user's filters; a click on the cover shows it.
  final bool blurred;
  final List<String> by, facts;
  final VoidCallback onCover;
  final void Function(Offset at)? onMenu;
  final Widget main;
  final List<(String, VoidCallback?)> buttons;

  static const coverWidth = 128.0;

  /// About how tall it is, for what's under it.
  static const height = 330.0;

  static Widget button(IconData? icon, String label, VoidCallback? run, {Widget? busy}) => FilledButton.icon(
        style: FilledButton.styleFrom(minimumSize: const Size(0, 42)),
        icon: busy ?? Icon(icon, size: 22),
        label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        onPressed: run,
      );

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), text = Theme.of(context).textTheme;
    final name = blurred ? tr('Blurred by your filters') : this.name;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 22, 20, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: coverWidth,
            height: coverWidth / app.settings.d('grid.aspect'),
            decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(Radii.sm),
                boxShadow: const [BoxShadow(color: Color.fromARGB(110, 0, 0, 0), blurRadius: 22, offset: Offset(0, 8))]),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(Radii.sm),
              child: Stack(fit: StackFit.expand, children: [
                blurred ? blurredCover(cover) : cover,
                Semantics(
                  button: true,
                  label: name,
                  child: Material(
                    type: MaterialType.transparency,
                    child: InkWell(onTap: onCover, onSecondaryTapUp: onMenu == null ? null : (d) => onMenu!(d.globalPosition)),
                  ),
                ),
              ]),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(name, maxLines: 4, overflow: TextOverflow.ellipsis, style: text.titleLarge?.copyWith(fontWeight: FontWeight.w700, height: 1.2)),
              if (by.isNotEmpty && !blurred)
                Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(by.join(', '), maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodyMedium?.copyWith(color: p.s.primary))),
              const SizedBox(height: 8),
              for (final f in facts)
                if (f.isNotEmpty) Text(f, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodyMedium?.copyWith(color: p.muted)),
            ]),
          ),
        ]),
        const SizedBox(height: 18),
        main,
        const SizedBox(height: Gaps.min),
        Row(children: [
          for (final (i, (label, run)) in buttons.indexed) ...[
            if (i > 0) const SizedBox(width: Gaps.min),
            Expanded(
              child: FilledButton(
                style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 36),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    backgroundColor: p.s.onSurface.withValues(alpha: .1),
                    foregroundColor: p.s.onSurface),
                onPressed: run,
                child: SlotLabel(label, maxLines: 1),
              ),
            ),
          ],
        ]),
      ]),
    );
  }
}

/// [head] with [rest] scrolling under it; in a low window it all scrolls as one.
class PickedBody extends StatelessWidget {
  const PickedBody({super.key, required this.head, required this.rest, this.list, this.controller});
  final Widget head;
  final List<Widget> rest;

  /// Another starts the list over.
  final Key? list;

  /// Given the height the list has.
  final ScrollController? Function(double height)? controller;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        if (box.maxHeight < 600) {
          return PlainRows(short: true, child: CustomScrollView(primary: false, slivers: [SliverToBoxAdapter(child: head), ...rest]));
        }
        return Column(children: [
          head,
          Expanded(
            child: PlainRows(
              short: true,
              child: TopFade(
                child: CustomScrollView(key: list, controller: controller?.call(box.maxHeight - PickedHead.height), primary: false, slivers: rest),
              ),
            ),
          ),
        ]);
      });
}
