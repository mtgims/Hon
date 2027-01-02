import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/l10n.dart';
import '../core/telemetry.dart';
import 'chapter_browse.dart';
import 'kit/kit.dart';
import 'tokens.dart';
import 'widgets.dart';

/// One of the figures in the line under a title.
class TitleFigure {
  const TitleFigure(this.text, {this.bold = '', this.icon, this.spoken = '', this.onTap});
  final String text;

  /// What a screen reader says for it, when [text] alone doesn't say what it is.
  final String spoken;

  /// The part of [text] drawn bold, the number in "20 chapters".
  final String bold;

  /// Drawn before it in the accent, as the star before a score.
  final IconData? icon;
  final VoidCallback? onTap;
}

/// A tab under the title, its content as slivers, and a count beside its name that follows
/// [TitlePage.counts].
class TitleTab {
  const TitleTab(this.label, this.slivers, {this.badge, this.aside = false});
  final String label;

  /// In a wide desktop window it goes under the title, instead of being a tab beside it.
  final bool aside;
  final String Function()? badge;
  final List<Widget> Function(BuildContext context) slivers;
}

/// Whether a title's page [width] wide lays the cover beside the title, rather than across the top.
bool titleWide(BuildContext c, double width) => isDesktop(c) ? width >= 600 : touchColumns(c, width, min: 600);

/// Whether a title's page [width] wide keeps the title at the left while its tabs fill the right.
bool titleSplit(BuildContext c, double width) => isDesktop(c) && width >= 960;

/// Whether a tab's content [width] wide goes in two columns.
bool aboutColumns(BuildContext c, double width) => isDesktop(c) ? width >= 860 : touchColumns(c, width, min: 860);

/// How the cover is shown: across the top with the title over it, beside the title, or not.
enum CoverLook { poster, side, none }

/// Draws the cover for a box; [blurred] when its detail won't be seen.
typedef CoverDrawer = Widget Function(BuildContext context, Size box, BoxFit fit, {bool blurred});

/// A title's page, for a catalogue title and a series or gallery alike: the cover (across the top
/// on a phone, beside the title with the cover blurred behind on wider screens), the title, what
/// it's like in a row of [figures], the page's [buttons], then [tabs] that stay under the bar as
/// the page scrolls. Its accent comes from the cover when the user wants it.
class TitlePage extends StatefulWidget {
  const TitlePage({
    super.key,
    required this.title,
    this.altTitle = '',
    this.cover,
    this.coverAspect = .7,
    this.look = CoverLook.poster,
    this.pills = const [],
    this.people,
    this.figures = const [],
    this.buttons,
    this.tags,
    this.actions = const [],
    required this.tabs,
    this.tab = 0,
    this.notice,
    this.onRefresh,
    this.onCoverTap,
    this.controller,
    this.wrapScroll,
    this.bottomRoom = 0,
    this.counts,
  });

  final String title, altTitle;

  /// The cover drawn in a box of the size given, as [fit] fits it; null for none.
  final CoverDrawer? cover;

  /// The cover's width to height, for the box it's drawn beside the title in.
  final double coverAspect;

  final CoverLook look;
  final List<String> pills;
  final Widget? people;
  final List<TitleFigure> figures;
  final Widget? buttons;

  /// Under the buttons, before the tabs.
  final Widget? tags;
  final List<Widget> actions;
  final List<TitleTab> tabs;
  final int tab;

  /// Shown above the tabs' content: loading, or what went wrong.
  final Widget? notice;
  final Future<void> Function()? onRefresh;
  final VoidCallback? onCoverTap;
  final ScrollController? controller;

  /// Wraps the scrolling part (a selection bar over it).
  final Widget Function(Widget scroll)? wrapScroll;

  /// Room left free at the page's end, for buttons floating over it.
  final double bottomRoom;

  /// When the tabs' counts change: only the tabs are built again.
  final Listenable? counts;

  @override
  State<TitlePage> createState() => TitlePageState();
}

class TitlePageState extends State<TitlePage> with SingleTickerProviderStateMixin {
  late final ScrollController _own = ScrollController(), _side = ScrollController();
  ScrollController get scroll => widget.controller ?? _own;
  late int tab = widget.tab.clamp(0, math.max(0, widget.tabs.length - 1));
  late final _fade = AnimationController(vsync: this, value: 1, duration: Motion.of(Motion.fast));

  /// The scroll offset at which the tabs' content starts under the bar.
  double _tabsPin = double.infinity;

  /// What's above the tabs changed its height (the text size, a rotation, tags that came): a page
  /// scrolled to its tabs or past them stays there, instead of resting with them half under the bar.
  void _pinTabs(double pin) {
    final moved = pin - _tabsPin;
    if (moved != 0 && _tabsPin.isFinite && scroll.hasClients && scroll.positions.length == 1 && scroll.offset >= _tabsPin - .5) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && scroll.hasClients && scroll.positions.length == 1 && !scroll.position.isScrollingNotifier.value) scroll.jumpTo(math.max(0, scroll.offset + moved));
      });
    }
    _tabsPin = pin;
  }

  final _headKey = GlobalKey(), _nameKey = GlobalKey();
  final _nameEnd = ValueNotifier(double.infinity);

  /// How far into the page its large title ends, as last laid out.
  double _findNameEnd() {
    final head = _headKey.currentContext?.findRenderObject(), name = _nameKey.currentContext?.findRenderObject();
    if (head is! RenderBox || name is! RenderBox || !head.hasSize || !name.hasSize) return _nameEnd.value;
    return name.localToGlobal(Offset(0, name.size.height), ancestor: head).dy;
  }

  @override
  void didUpdateWidget(TitlePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (tab >= widget.tabs.length) tab = math.max(0, widget.tabs.length - 1);
  }

  @override
  void dispose() {
    _own.dispose();
    _side.dispose();
    _fade.dispose();
    _nameEnd.dispose();
    super.dispose();
  }

  /// Shows tab [i]; past the tabs, the new content starts under them.
  void show(int i) {
    if (i == tab) return;
    setState(() => tab = i);
    _fade.duration = Motion.of(Motion.fast);
    _fade.forward(from: 0);
    if (scroll.hasClients && scroll.offset > _tabsPin) scroll.jumpTo(_tabsPin);
  }

  List<String> get _labels => [
        for (final t in widget.tabs)
          if (t.badge?.call() case final b? when b.isNotEmpty) '${t.label} $b' else t.label,
      ];

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        if (titleSplit(context, box.maxWidth)) return _split(context, box.biggest);
        final wide = titleWide(context, box.maxWidth);
        final look = widget.cover == null
            ? CoverLook.none
            : wide && widget.look == CoverLook.poster
                ? CoverLook.side
                : widget.look;
        final top = MediaQuery.paddingOf(context).top;
        final ios = iosStyle(context);
        final barH = top + (ios ? Glass.bar + 4 : kToolbarHeight), tabsH = _Segments.heightOf(context) + 16;
        final pad = wide ? 32.0 : isDesktop(context) ? math.max(20.0, ChapterBrowse.roomOf(context)) : 20.0;
        final room = math.max(pad, (box.maxWidth - 1180) / 2);
        final heroH = look == CoverLook.poster ? math.min(box.maxWidth * 1.15, math.max(380.0, box.maxHeight * .64)).clamp(340.0, 560.0) : 0.0;
        final coverW = look == CoverLook.side ? (wide ? (box.maxWidth * .24).clamp(170.0, 250.0) : 118.0) : 0.0;
        final coverH = coverW / widget.coverAspect;
        final backH = switch (look) {
          CoverLook.poster => heroH,
          CoverLook.side => barH + coverH + 160,
          CoverLook.none => 0.0,
        };
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _nameEnd.value = _findNameEnd();
        });
        // Where the bar has filled in.
        final fill = switch (look) {
          // Filled in before the title over the cover reaches the bar, so the two never cross.
          CoverLook.poster => math.max(0.0, heroH - barH - 300),
          CoverLook.side => math.max(0.0, backH - barH - 200),
          CoverLook.none => 0.0,
        };

        Widget head;
        if (look == CoverLook.poster) {
          head = GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: widget.onCoverTap,
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: heroH - barH),
              child: Align(
                alignment: Alignment.bottomLeft,
                child: Padding(padding: EdgeInsets.fromLTRB(room, 0, room, 4), child: _titleBlock(context, onImage: true)),
              ),
            ),
          );
        } else {
          final cover = look == CoverLook.none ? null : _coverBox(context, Size(coverW, coverH));
          final info = Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            _titleBlock(context, onImage: false),
            if (wide) ..._afterTitle(context, wide: true),
          ]);
          head = Padding(
            padding: EdgeInsets.fromLTRB(room, 8, room, 0),
            child: cover == null
                ? info
                : Row(crossAxisAlignment: wide ? CrossAxisAlignment.end : CrossAxisAlignment.center, children: [
                    cover,
                    SizedBox(width: wide ? 36 : 16),
                    Expanded(child: info),
                  ]),
          );
        }
        final below = look == CoverLook.poster || !wide;
        final multi = widget.tabs.length > 1;
        // Outside the iOS style the tabs scroll under the bar and show in it from there.
        final inBar = multi && !ios;
        final end = 24 + widget.bottomRoom + BarRoom.of(context);
        final edge = ios ? _PageEdge(scroll, bar: barH, tabs: multi ? tabsH : 0, from: fill, tabsPin: () => _tabsPin) : null;
        final slivers = <Widget>[
          SliverPersistentHeader(
            pinned: true,
            delegate: _BarDelegate(
              height: barH,
              top: top,
              scroll: scroll,
              fill: fill,
              owner: this,
              onImage: look == CoverLook.poster,
              title: widget.title,
              actions: widget.actions,
              edge: edge,
              page: inBar ? this : null,
              tab: tab,
            ),
          ),
          SliverToBoxAdapter(child: KeyedSubtree(key: _headKey, child: head)),
          if (below)
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(room, 0, room, 0),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: _afterTitle(context, wide: false)),
              ),
            ),
          if (multi)
            SliverLayoutBuilder(builder: (context, c) {
              _pinTabs(math.max(0, c.precedingScrollExtent - barH + (inBar ? tabsH : 0)));
              return SliverPersistentHeader(pinned: !inBar, delegate: _TabsDelegate(this, room: room, height: tabsH, edge: edge));
            })
          else
            const SliverToBoxAdapter(child: SizedBox(height: 12)),
          if (widget.notice != null) SliverToBoxAdapter(child: Padding(padding: EdgeInsets.fromLTRB(room, 8, room, 0), child: widget.notice)),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(room, 8, room, 0),
            sliver: SliverFadeTransition(
              opacity: _fade,
              sliver: SliverMainAxisGroup(slivers: widget.tabs.isEmpty ? const [SliverToBoxAdapter()] : widget.tabs[tab].slivers(context)),
            ),
          ),
          // A short tab, picked once the tabs are under the bar, keeps them there.
          if (multi)
            SliverLayoutBuilder(builder: (context, c) {
              final need = _tabsPin + c.viewportMainAxisExtent - c.precedingScrollExtent - end;
              return SliverToBoxAdapter(child: SizedBox(height: math.max(0, need)));
            }),
          // The list can have more room under it than the page: a selection's bar.
          SliverToBoxAdapter(child: Builder(builder: (context) => SizedBox(height: 24 + widget.bottomRoom + BarRoom.of(context)))),
        ];
        Widget view = CustomScrollView(controller: scroll, physics: const AlwaysScrollableScrollPhysics(), slivers: slivers);
        if (widget.onRefresh != null) view = RefreshIndicator(onRefresh: widget.onRefresh!, edgeOffset: barH, child: view);
        if (widget.wrapScroll != null) view = widget.wrapScroll!(view);
        final p = Palette(context);
        return ColoredBox(
          color: p.page,
          child: Stack(children: [
            if (look != CoverLook.none)
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                height: backH,
                child: _Backdrop(scroll: scroll, look: look, height: backH, cover: widget.cover!),
              ),
            Positioned.fill(child: ChapterBrowse(bottom: widget.bottomRoom + BarRoom.of(context), room: room, child: view)),
          ]),
        );
      });

  Widget _coverBox(BuildContext context, Size size) => Semantics(
        button: widget.onCoverTap != null,
        label: widget.onCoverTap == null ? null : tr('Read'),
        child: GestureDetector(
          onTap: widget.onCoverTap,
          child: Container(
            width: size.width,
            height: size.height,
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(Radii.md), boxShadow: const [
              BoxShadow(color: Color.fromARGB(110, 0, 0, 0), blurRadius: 36, offset: Offset(0, 14)),
            ]),
            child: ClipRRect(borderRadius: BorderRadius.circular(Radii.md), child: widget.cover!(context, size, BoxFit.cover)),
          ),
        ),
      );

  /// A wide desktop window: the title stays at the left, its tabs' content scrolls beside it.
  Widget _split(BuildContext context, Size box) {
    _tabsPin = 0;
    final p = Palette(context);
    final look = widget.cover == null ? CoverLook.none : CoverLook.side;
    const margin = 24.0;
    final edge = math.max(margin, (box.width - 1480) / 2);
    final leftW = (box.width * .3).clamp(320.0, 400.0);
    // Short enough to leave the buttons in sight.
    final coverH = math.min(230 / widget.coverAspect, box.height * .4), coverW = math.min(leftW, coverH * widget.coverAspect);
    final backH = math.min(box.height, 680.0);
    // Room beside the cover for its shadow, so the list doesn't cut it.
    final shadow = math.min(edge, 56.0);
    final beside = [for (final (i, t) in widget.tabs.indexed) if (!t.aside) i];
    // With nothing to go beside the title, what would go under it does.
    final shown = beside.isEmpty ? [for (final (i, _) in widget.tabs.indexed) i] : beside;
    final now = shown.contains(tab) ? tab : shown.firstOrNull;
    Widget list = CustomScrollView(controller: scroll, physics: const AlwaysScrollableScrollPhysics(), slivers: [
      if (widget.notice != null) SliverToBoxAdapter(child: Padding(padding: const EdgeInsets.only(top: 8, right: margin), child: widget.notice)),
      SliverPadding(
        padding: const EdgeInsets.only(top: 14, right: margin),
        sliver: SliverFadeTransition(
          opacity: _fade,
          sliver: SliverMainAxisGroup(slivers: now == null ? const [SliverToBoxAdapter()] : widget.tabs[now].slivers(context)),
        ),
      ),
      SliverToBoxAdapter(child: Builder(builder: (context) => SizedBox(height: 24 + widget.bottomRoom + BarRoom.of(context)))),
    ]);
    if (widget.onRefresh != null) list = RefreshIndicator(onRefresh: widget.onRefresh!, child: list);
    list = PlainRows(child: TopFade(child: list));
    if (widget.wrapScroll != null) list = widget.wrapScroll!(list);
    return ColoredBox(
      color: p.page,
      child: Stack(children: [
        if (look != CoverLook.none)
          Positioned(left: 0, right: 0, top: 0, height: backH, child: _Backdrop(scroll: null, look: look, height: backH, cover: widget.cover!)),
        Positioned.fill(
          top: MediaQuery.paddingOf(context).top,
          child: Column(children: [
            SizedBox(
              height: kToolbarHeight,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Row(children: [if (hasPageBelow(context)) const BackButton(), const Spacer(), if (widget.actions.isNotEmpty) barActions(context, widget.actions)]),
              ),
            ),
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(left: edge - shadow, right: edge - margin),
                child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  SizedBox(
                    width: shadow + leftW,
                    child: TopFade(child: CustomScrollView(
                      controller: _side,
                      slivers: [SliverPadding(padding: EdgeInsets.only(left: shadow), sliver: SliverMainAxisGroup(slivers: [
                        SliverToBoxAdapter(child: Padding(padding: const EdgeInsets.only(top: TopFade.height), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        if (look != CoverLook.none) ...[_coverBox(context, Size(coverW, coverW / widget.coverAspect)), const SizedBox(height: 20)],
                        _titleBlock(context, onImage: false),
                        ..._afterTitle(context, wide: false),
                        ]))),
                        const SliverToBoxAdapter(child: SizedBox(height: 20)),
                        if (beside.isNotEmpty)
                          for (final t in widget.tabs)
                            if (t.aside) ...t.slivers(context),
                        const SliverToBoxAdapter(child: SizedBox(height: 24)),
                      ]))],
                    )),
                  ),
                  const SizedBox(width: 40),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      if (shown.length > 1)
                        ListenableBuilder(
                          listenable: widget.counts ?? const _Never(),
                          builder: (_, _) => Padding(
                            padding: const EdgeInsets.only(right: margin),
                            child: _PlainTabs(labels: [for (final i in shown) _labels[i]], current: shown.indexOf(now!), onTap: (i) => show(shown[i])),
                          ),
                        ),
                      Expanded(child: ChapterBrowse(bottom: widget.bottomRoom + BarRoom.of(context), room: margin, child: list)),
                    ]),
                  ),
                ]),
              ),
            ),
          ]),
        ),
      ]),
    );
  }

  Widget _titleBlock(BuildContext context, {required bool onImage}) {
    final text = Theme.of(context).textTheme, p = Palette(context);
    final shadow = onImage ? [Shadow(color: p.page.withValues(alpha: .7), blurRadius: 18)] : null;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      if (widget.pills.isNotEmpty) ...[
        Wrap(spacing: Gaps.min / 2, runSpacing: Gaps.min / 2, children: [
          for (final (i, s) in widget.pills.indexed) _Pill(s, strong: i == 0),
        ]),
        const SizedBox(height: 10),
      ],
      Semantics(
        key: _nameKey,
        header: true,
        child: FoldTitle(widget.title,
            lines: app.settings.d('detail.titleLines').round(),
            style: (onImage ? text.headlineMedium : text.headlineSmall)
                ?.copyWith(fontWeight: FontWeight.w800, height: 1.12, letterSpacing: -.2, shadows: shadow)),
      ),
      if (widget.altTitle.isNotEmpty && widget.altTitle != widget.title)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: TitleText(widget.altTitle, maxLines: 2, style: text.bodyMedium?.copyWith(color: p.muted, shadows: shadow)),
        ),
      if (widget.people != null) Padding(padding: const EdgeInsets.only(top: 6), child: widget.people!),
    ]);
  }

  List<Widget> _afterTitle(BuildContext context, {required bool wide}) => [
        if (widget.figures.isNotEmpty)
          Padding(
            padding: EdgeInsets.only(top: wide ? 18 : 16),
            child: wide ? ConstrainedBox(constraints: const BoxConstraints(maxWidth: 560), child: _Figures(widget.figures)) : _Figures(widget.figures),
          ),
        if (widget.buttons != null)
          Padding(
            padding: EdgeInsets.only(top: wide ? 18 : 16),
            child: wide ? ConstrainedBox(constraints: const BoxConstraints(maxWidth: 760), child: widget.buttons) : widget.buttons,
          ),
        if (widget.tags != null) Padding(padding: EdgeInsets.only(top: wide ? 18 : 16), child: widget.tags),
      ];
}

/// The cover behind the page's top, scrolling with it: sharp across the top of a phone (more slowly
/// than the page), blurred behind the title on wider screens.
class _Backdrop extends StatelessWidget {
  const _Backdrop({required this.scroll, required this.look, required this.height, required this.cover});

  /// The page it scrolls away with; null to stay.
  final ScrollController? scroll;
  final CoverLook look;
  final double height;
  final CoverDrawer cover;

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), width = MediaQuery.sizeOf(context).width;
    final poster = look == CoverLook.poster;
    Widget image = cover(context, Size(width, height), BoxFit.cover, blurred: !poster);
    if (!poster) {
      // Blurred from a small picture: the blur hides the detail a large one would cost.
      image = ImageFiltered(imageFilter: ui.ImageFilter.blur(sigmaX: 36, sigmaY: 36, tileMode: TileMode.decal), child: image);
    }
    final layers = Stack(fit: StackFit.expand, children: [
      UnderFade(child: poster ? image : Transform.scale(scale: 1.25, child: image)),
      if (poster)
        const DecoratedBox(
            decoration: BoxDecoration(
                gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: [0, .1, .3],
                    colors: [Color.fromARGB(170, 0, 0, 0), Color.fromARGB(90, 0, 0, 0), Color.fromARGB(0, 0, 0, 0)])))
      else
        // Chapters are read over it when it stays.
        ColoredBox(color: p.page.withValues(alpha: this.scroll == null ? .66 : .5)),
      DecoratedBox(
          decoration: BoxDecoration(
              gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: poster ? const [.4, .72, 1] : const [.45, .8, 1],
                  colors: [p.page.withValues(alpha: 0), p.page.withValues(alpha: .82), p.page]))),
    ]);
    final scroll = this.scroll;
    if (scroll == null) return ClipRect(child: RepaintBoundary(child: ExcludeSemantics(child: layers)));
    return ClipRect(
      clipper: _GrownClip(scroll),
      child: ListenableBuilder(
        listenable: scroll,
        child: RepaintBoundary(child: ExcludeSemantics(child: layers)),
        builder: (context, child) {
          final at = scroll.hasClients && scroll.positions.length == 1 ? scroll.offset : 0.0;
          if (at * (poster ? .5 : 1) >= height) return const SizedBox.shrink();
          // Pulled down past the top: the picture grows to fill.
          if (at < 0) return Transform.scale(scale: 1 - at / height, alignment: Alignment.topCenter, child: child);
          return Transform.translate(offset: Offset(0, -at * (poster ? .5 : 1)), child: child);
        },
      ),
    );
  }
}

/// A box's own bounds, and as much under them as [scroll] is pulled past its top.
class _GrownClip extends CustomClipper<Rect> {
  const _GrownClip(this.scroll) : super(reclip: scroll);
  final ScrollController scroll;

  @override
  Rect getClip(Size size) {
    final at = scroll.hasClients && scroll.positions.length == 1 ? scroll.offset : 0.0;
    return Rect.fromLTRB(0, 0, size.width, size.height + math.max(0, -at));
  }

  @override
  bool shouldReclip(_GrownClip old) => old.scroll != scroll;
}

/// The page's bar: clear over the cover, filling in as the title scrolls under it, which then
/// shows in it.
class _BarDelegate extends SliverPersistentHeaderDelegate {
  _BarDelegate({
    required this.height,
    required this.top,
    required this.scroll,
    required this.fill,
    required this.owner,
    required this.onImage,
    required this.title,
    required this.actions,
    required this.edge,
    required this.page,
    required this.tab,
  });
  final double height, top, fill;
  final TitlePageState owner;
  final ScrollController scroll;
  final bool onImage;

  /// What the page fades into in the iOS style; null outside it.
  final _PageEdge? edge;
  bool get ios => edge != null;
  final String title;
  final List<Widget> actions;

  /// The page whose tabs show in the bar once they've scrolled under it; null to keep its title.
  final TitlePageState? page;
  final int tab;

  @override
  double get minExtent => height;
  @override
  double get maxExtent => height;

  @override
  bool shouldRebuild(_BarDelegate old) =>
      old.height != height || old.top != top || old.fill != fill || old.owner != owner || old.onImage != onImage || old.title != title || old.actions != actions || old.edge != edge || old.scroll != scroll || old.page != page || old.tab != tab;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) => ListenableBuilder(
        listenable: Listenable.merge([scroll, owner._nameEnd, page?.widget.counts ?? const _Never()]),
        builder: (context, _) {
          final p = Palette(context), theme = Theme.of(context);
          final at = scroll.hasClients && scroll.positions.length == 1 ? scroll.offset : 0.0;
          final f = edge?.strength ?? ((at - fill) / 80).clamp(0.0, 1.0);
          // Once the large title has gone under the bar, so the two never show at once.
          final t = ((at - owner._findNameEnd() - Glass.edgeFade) / 24).clamp(0.0, 1.0);
          // The tabs taking the title's place, as they pass under the bar.
          final k = page == null ? 0.0 : ((at - page!._tabsPin + 40) / 40).clamp(0.0, 1.0);
          // The bar itself comes in sooner, from clear to solid as the buttons above the tabs pass under it.
          final solid = page == null ? 0.0 : ((at - page!._tabsPin + 130) / 90).clamp(0.0, 1.0);
          final light = onImage && f < .5;
          final fg = light ? Colors.white : p.s.onSurface;
          final circle = onImage ? Color.fromARGB((90 * (1 - f)).round(), 0, 0, 0) : Colors.transparent;
          final dark = light || theme.brightness == Brightness.dark;
          final back = hasPageBelow(context);
          final titleStyle = theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700, color: p.s.onSurface);
          Widget middle;
          if (ios) {
            // A capsule of glass over the content, as iOS shows a title the page scrolled away.
            middle = t == 0
                ? const SizedBox.shrink()
                : Opacity(
                    opacity: t,
                    child: Center(
                      child: glass(context, const StadiumBorder(),
                          height: Glass.control,
                          shadow: .12,
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Center(
                              widthFactor: 1,
                              child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)))),
                    ),
                  );
          } else if (page != null) {
            middle = k == 0
                ? const SizedBox.shrink()
                : Opacity(opacity: k, child: IgnorePointer(ignoring: k < .5, child: _BarTabs(labels: page!._labels, current: tab, onTap: page!.show)));
          } else {
            middle = Opacity(opacity: t, child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: titleStyle));
          }
          final Widget ground;
          if (ios) {
            ground = CustomPaint(painter: _FadePainter(edge!, p.page, behindTabs: false));
          } else {
            ground = Stack(fit: StackFit.expand, children: [
              // Until the tabs reach it, the page scrolls under clear buttons: one bar, not one before it.
              if (page == null)
                Opacity(opacity: f, child: ColoredBox(color: p.s.surfaceContainer))
              else if (solid > 0)
                Opacity(opacity: solid, child: ColoredBox(color: p.s.surfaceContainer)),
            ]);
          }
          // Off the cover and before the tabs, the buttons sit on circles of their own.
          final tonal = !ios && page != null && f > 0 && solid < 1
              ? Color.lerp(circle, p.s.surfaceContainerHigh, f * (1 - solid))!
              : circle;
          return AnnotatedRegion<SystemUiOverlayStyle>(
            value: dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
            child: Stack(fit: StackFit.expand, children: [
              ground,
              Padding(
                padding: EdgeInsets.only(top: top, left: 4, right: ios ? Glass.margin : 4),
                child: IconButtonTheme(
                  data: IconButtonThemeData(style: IconButton.styleFrom(foregroundColor: fg, backgroundColor: tonal)),
                  child: Row(children: [
                    if (back) (ios ? SizedBox(width: Glass.leadingWidth - 4, child: glassBack(context)) : BackButton(color: fg)),
                    if (!back) const SizedBox(width: 12),
                    Expanded(child: middle),
                    if (actions.isNotEmpty) barActions(context, actions),
                  ]),
                ),
              ),
            ]),
          );
        },
      );
}

/// Where a page in the iOS style fades out under its floating buttons, and under its tabs once
/// they rest there: one fade from the screen's top, which grows down behind the tabs as they come.
/// The bar and the tabs each paint their part of it, being the only things over the content.
class _PageEdge {
  const _PageEdge(this.scroll, {required this.bar, required this.tabs, required this.from, required this.tabsPin});
  final ScrollController scroll;

  /// Their heights; no [tabs]: 0.
  final double bar, tabs;

  /// The offset at which it starts to show.
  final double from;
  final double Function() tabsPin;

  static const _most = .97;

  double get _at => scroll.hasClients && scroll.positions.length == 1 ? scroll.offset : 0.0;

  double get strength => ((_at - from) / 140).clamp(0.0, 1.0);

  /// The tabs' top on the screen.
  double get tabsTop => tabs == 0 ? double.infinity : bar + math.max(0, tabsPin() - _at);

  /// Its last solid row, and the first clear one.
  (double, double) get _span {
    final there = tabs == 0 ? 0.0 : (1 - (tabsTop - bar) / (tabs + Glass.edgeFade)).clamp(0.0, 1.0);
    return (
      ui.lerpDouble(bar - Glass.edgeFade, bar + tabs * .5, there)!,
      ui.lerpDouble(bar + Glass.edgeFade, bar + tabs + Glass.edgeFade / 2, there)!,
    );
  }

  double get end => _span.$2;

  Gradient gradient(Color page) {
    final (solid, end) = _span;
    const steps = 8;
    return LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, stops: [
      for (var i = 0; i <= steps; i++) (solid + (end - solid) * i / steps) / end,
    ], colors: [
      for (var i = 0; i <= steps; i++) page.withValues(alpha: _most * strength * (1 - Curves.easeInOut.transform(i / steps))),
    ]);
  }

  @override
  bool operator ==(Object other) => other is _PageEdge && other.scroll == scroll && other.bar == bar && other.tabs == tabs && other.from == from;
  @override
  int get hashCode => Object.hash(scroll, bar, tabs, from);
}

class _FadePainter extends CustomPainter {
  _FadePainter(this.edge, this.page, {required this.behindTabs}) : super(repaint: edge.scroll);
  final _PageEdge edge;
  final Color page;
  final bool behindTabs;

  @override
  void paint(Canvas canvas, Size size) {
    if (edge.strength == 0) return;
    final tabs = edge.tabsTop, end = edge.end;
    // Over the tabs it would dim them: from their top on, theirs is behind them.
    final from = behindTabs ? tabs : 0.0, to = behindTabs ? end : math.min(end, tabs);
    if (to <= from) return;
    canvas
      ..save()
      ..translate(0, -from)
      ..drawRect(Rect.fromLTRB(0, from, size.width, to), Paint()..shader = edge.gradient(page).createShader(Rect.fromLTRB(0, 0, size.width, end)))
      ..restore();
  }

  @override
  bool shouldRepaint(_FadePainter old) => old.edge != edge || old.page != page || old.behindTabs != behindTabs;
}

/// The tabs in the bar: the current one underlined, as Android's.
class _BarTabs extends StatelessWidget {
  const _BarTabs({required this.labels, required this.current, required this.onTap});
  final List<String> labels;
  final int current;
  final void Function(int) onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), style = Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600);
    final n = labels.length;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: LayoutBuilder(builder: (context, box) {
          final w = box.maxWidth / n;
          return Stack(children: [
            Row(children: [
              for (var i = 0; i < n; i++)
                Expanded(
                  child: Semantics(
                    selected: i == current,
                    button: true,
                    child: InkWell(
                      onTap: () => onTap(i),
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: SlotLabel(labels[i], style: style?.copyWith(color: i == current ? p.s.onSurface : p.muted)),
                        ),
                      ),
                    ),
                  ),
                ),
            ]),
            AnimatedPositioned(
              duration: Motion.of(Motion.medium),
              curve: Curves.easeOutCubic,
              left: w * current + 12,
              width: w - 24,
              bottom: 0,
              height: 3,
              child: DecoratedBox(
                  decoration: BoxDecoration(color: p.s.primary, borderRadius: const BorderRadius.vertical(top: Radius.circular(Radii.xs)))),
            ),
          ]);
        }),
      ),
    );
  }
}

/// The tabs, kept under the bar once they reach it.
class _TabsDelegate extends SliverPersistentHeaderDelegate {
  _TabsDelegate(this.page, {required this.room, required this.height, required this.edge});
  final TitlePageState page;
  final _PageEdge? edge;
  final double room, height;

  @override
  double get minExtent => height;
  @override
  double get maxExtent => height;

  @override
  bool shouldRebuild(_TabsDelegate old) => true;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    final edge = this.edge;
    return CustomPaint(
      painter: edge == null ? null : _FadePainter(edge, Palette(context).page, behindTabs: true),
      child: Padding(
        padding: EdgeInsets.fromLTRB(room, 8, room, 8),
        child: Align(
          alignment: Alignment.centerLeft,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: ListenableBuilder(
              listenable: page.widget.counts ?? const _Never(),
              builder: (context, _) => _Segments(
                labels: page._labels,
                current: page.tab,
                onTap: page.show,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Tabs as words in a line, the current one underlined.
class _PlainTabs extends StatelessWidget {
  const _PlainTabs({required this.labels, required this.current, required this.onTap});
  final List<String> labels;
  final int current;
  final void Function(int) onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), style = Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(children: [
        for (final (i, l) in labels.indexed)
          Semantics(
            button: true,
            selected: i == current,
            child: InkWell(
              borderRadius: BorderRadius.circular(Radii.sm),
              onTap: () => onTap(i),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Container(
                  height: 40,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(border: Border(bottom: BorderSide(width: 2, color: i == current ? p.s.primary : Colors.transparent))),
                  child: Text(l, style: style?.copyWith(color: i == current ? p.s.onSurface : p.muted)),
                ),
              ),
            ),
          ),
      ]),
    );
  }
}

/// Equal tabs on a track, the current one on a thumb that slides to it.
class _Segments extends StatelessWidget {
  const _Segments({required this.labels, required this.current, required this.onTap});
  final List<String> labels;
  final int current;
  final void Function(int) onTap;

  static TextStyle? _style(BuildContext context) => Theme.of(context).textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600);

  /// With room for a label on two lines, whatever the labels, so a count that comes in moves nothing.
  static double heightOf(BuildContext context) => math.max(48, measureText(context, 'Ag\nAg', _style(context)).height) + 2 * Glass.inset;

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), style = _style(context), height = heightOf(context);
    final n = labels.length;
    final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.lg));
    Widget track(Widget child) => iosStyle(context)
        ? glass(context, shape, height: height, padding: const EdgeInsets.all(Glass.inset), shadow: .12, child: child)
        : Container(
            height: height,
            padding: const EdgeInsets.all(Glass.inset),
            decoration: ShapeDecoration(color: p.s.surfaceContainerHigh, shape: shape),
            child: child);
    return track(LayoutBuilder(builder: (context, box) {
        final w = box.maxWidth / n;
        return Stack(children: [
          AnimatedPositioned(
            duration: Motion.of(Motion.medium),
            curve: Curves.easeOutCubic,
            left: w * current,
            width: w,
            top: 0,
            bottom: 0,
            child: DecoratedBox(
                decoration: BoxDecoration(color: p.s.surfaceContainerHighest, borderRadius: BorderRadius.circular(Radii.md))),
          ),
          Row(children: [
            for (var i = 0; i < n; i++)
              Expanded(
                child: Semantics(
                  selected: i == current,
                  button: true,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(Radii.md),
                    onTap: () => onTap(i),
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        child: SlotLabel(labels[i],
                            maxLines: 2, style: style?.copyWith(color: i == current ? p.s.onSurface : p.muted)),
                      ),
                    ),
                  ),
                ),
              ),
          ]),
        ]);
      }));
  }
}

/// The figures under a title, in one line: spread across it when they fit, drawn smaller when
/// they don't, so none goes to a line of its own.
class _Figures extends StatelessWidget {
  const _Figures(this.figures);
  final List<TitleFigure> figures;

  static const _gap = 16.0;

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), text = Theme.of(context).textTheme;
    final base = text.bodyLarge?.copyWith(color: p.muted);
    final strong = text.titleMedium?.copyWith(fontWeight: FontWeight.w700, color: p.s.onSurface);
    final iconSize = (strong?.fontSize ?? 16) * MediaQuery.textScalerOf(context).scale(1);
    InlineSpan span(TitleFigure f) {
      final at = f.bold.isEmpty ? -1 : f.text.indexOf(f.bold);
      return TextSpan(style: base, children: [
        if (at < 0)
          TextSpan(text: f.text)
        else ...[
          TextSpan(text: f.text.substring(0, at)),
          TextSpan(text: f.bold, style: strong),
          TextSpan(text: f.text.substring(at + f.bold.length)),
        ],
      ]);
    }

    double width(TitleFigure f) => measureText(context, f.text, f.bold.isEmpty ? base : strong).width + (f.icon == null ? 0 : iconSize + 4);
    Widget item(TitleFigure f) => Semantics(
          label: f.spoken.isEmpty ? f.text : f.spoken,
          excludeSemantics: true,
          button: f.onTap != null,
          child: InkWell(
            borderRadius: BorderRadius.circular(Radii.sm),
            onTap: f.onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                if (f.icon != null) ...[Icon(f.icon, size: iconSize, color: p.s.primary), const SizedBox(width: 4)],
                Text.rich(span(f), maxLines: 1, softWrap: false),
              ]),
            ),
          ),
        );
    return LayoutBuilder(builder: (context, box) {
      final need = figures.fold(0.0, (w, f) => w + width(f)) + _gap * (figures.length - 1);
      final row = Row(
        mainAxisSize: need <= box.maxWidth ? MainAxisSize.max : MainAxisSize.min,
        // A few are centred; more spread from edge to edge.
        mainAxisAlignment: figures.length > 2 ? MainAxisAlignment.spaceBetween : MainAxisAlignment.center,
        spacing: _gap,
        children: [for (final f in figures) item(f)],
      );
      return need <= box.maxWidth ? row : FittedBox(fit: BoxFit.scaleDown, alignment: AlignmentDirectional.centerStart, child: row);
    });
  }
}

class _Pill extends StatelessWidget {
  const _Pill(this.text, {required this.strong});
  final String text;
  final bool strong;
  @override
  Widget build(BuildContext context) {
    final p = Palette(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: strong ? p.s.primary : p.s.onSurface.withValues(alpha: .14),
        borderRadius: BorderRadius.circular(Radii.xs),
      ),
      child: Text(text,
          style: Theme.of(context).textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700, color: strong ? p.s.onPrimary : p.s.onSurface)),
    );
  }
}

/// A title's whole screen in its cover's colours, buttons that float over the page too, once
/// they're known and when the user wants them.
class CoverTheme extends StatefulWidget {
  const CoverTheme({super.key, required this.colors, required this.child});

  /// The key the cover's colour is kept under, and the cover once it's found.
  final (String, ImageProvider?)? colors;
  final Widget child;
  @override
  State<CoverTheme> createState() => _CoverThemeState();
}

class _CoverThemeState extends State<CoverTheme> {
  int? _seed;

  /// Opened before its colour was known: drawn without one until it is, never in another first.
  var _waiting = false;

  @override
  void initState() {
    super.initState();
    _find(opening: true);
  }

  @override
  void didUpdateWidget(CoverTheme oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.colors?.$1 != widget.colors?.$1 || oldWidget.colors?.$2 == null && widget.colors?.$2 != null) _find();
  }

  void _find({bool opening = false}) {
    final c = widget.colors;
    if (c == null || c.$1.isEmpty) return;
    final (known, seed) = app.coverColors.known(c.$1);
    if (known) {
      _seed = seed;
      _waiting = false;
      return;
    }
    final image = c.$2;
    if (opening) _waiting = image != null || app.coverColors.onItsWay(c.$1);
    Future<int?> own() async => image == null ? null : app.coverColors.of(c.$1, () => coverPixels(image));
    Future<int?> find() async {
      final fromList = app.coverColors.now(c.$1);
      if (fromList == null) return own();
      final seed = await fromList;
      return app.coverColors.known(c.$1).$1 ? seed : own();
    }

    Telemetry.span('title.color', find, {'fromList': app.coverColors.onItsWay(c.$1)}).then((s) {
      if (!mounted || widget.colors?.$1 != c.$1 || s == _seed && !_waiting) return;
      setState(() {
        _seed = s;
        _waiting = false;
      });
    });
  }

  static final _themes = <(ThemeData, int?), ThemeData>{};

  /// [base] around [seed], or without any accent.
  static ThemeData _themed(ThemeData base, int? seed) {
    final key = (base, seed);
    final kept = _themes[key];
    if (kept != null) return kept;
    final b = base.colorScheme;
    final s = seed == null
        ? b.copyWith(
            primary: b.onSurfaceVariant,
            onPrimary: b.surface,
            primaryContainer: b.surfaceContainerHighest,
            onPrimaryContainer: b.onSurface,
            secondaryContainer: b.surfaceContainerHighest,
            onSecondaryContainer: b.onSurface)
        : ColorScheme.fromSeed(seedColor: Color(seed), brightness: base.brightness, dynamicSchemeVariant: DynamicSchemeVariant.vibrant);
    final t = base.copyWith(
      colorScheme: b.copyWith(
        primary: s.primary,
        onPrimary: s.onPrimary,
        primaryContainer: s.primaryContainer,
        onPrimaryContainer: s.onPrimaryContainer,
        secondaryContainer: s.secondaryContainer,
        onSecondaryContainer: s.onSecondaryContainer,
        surfaceTint: s.primary,
      ),
    );
    if (_themes.length > 16) _themes.remove(_themes.keys.first);
    return _themes[key] = t;
  }

  @override
  Widget build(BuildContext context) => Watch(
        on: [app.settings.part('detail.coverColors')],
        builder: (context, _) {
          final base = Theme.of(context), plain = _seed == null && !_waiting || !app.settings.b('detail.coverColors');
          // Around the page either way: put there later, it would build the page anew.
          return Theme(data: plain ? base : _themed(base, _seed), child: widget.child);
        },
      );
}

/// A cover from an address [at] gives for a width in pixels, drawn as [TitlePage.cover] asks.
CoverDrawer urlCover(String Function(int px) at, {String? source}) => (context, box, fit, {blurred = false}) {
      final p = Palette(context);
      final px = (box.width * MediaQuery.devicePixelRatioOf(context)).ceil();
      final url = at(px);
      if (url.isEmpty) return ColoredBox(color: p.raised, child: const NoCover());
      return ColoredBox(
        color: p.raised,
        child: CoverImage(BoxImage.of(context, AppImage.url(url, source: source), box, fit),
            fit: fit, errorBuilder: (_, _, _) => const NoCover()),
      );
    };

/// What a title is, a row each: what it is, then its value, with a rule between rows.
class DetailsTable extends StatelessWidget {
  const DetailsTable(this.rows, {super.key});
  final List<(String, Widget)> rows;

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), style = Theme.of(context).textTheme.bodyMedium;
    final label = style?.copyWith(color: p.muted);
    final width = rows.map((r) => measureText(context, r.$1, label).width).fold(0.0, math.max).ceilToDouble();
    return LayoutBuilder(builder: (context, box) {
      // A label column wider than a third of the row puts each label over its value.
      final above = width > box.maxWidth / 3;
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final (i, (name, value)) in rows.indexed)
          DecoratedBox(
            decoration: BoxDecoration(border: i == 0 ? null : Border(top: BorderSide(color: p.border.withValues(alpha: .6)))),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: DefaultTextStyle.merge(
                  style: style,
                  child: above
                      ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(name, style: label), const SizedBox(height: 2), value])
                      : Row(children: [
                          SizedBox(width: width, child: Text(name, style: label)),
                          const SizedBox(width: 20),
                          Expanded(child: value),
                        ]),
                ),
              ),
            ),
          ),
      ]);
    });
  }
}

/// A heading over a part of a tab.
class TitleHeading extends StatelessWidget {
  const TitleHeading(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 20, bottom: 6),
        child: Semantics(
          header: true,
          child: Text(text, style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
        ),
      );
}

/// One of [TitleButtons]' buttons after the main one: [on] fills it with the accent. [onTap]
/// gets the button's own context, for a menu to come from it.
class TitleButton {
  const TitleButton(this.icon, this.label, this.onTap, {this.on = false});
  final Widget icon;
  final String label;
  final void Function(BuildContext button)? onTap;
  final bool on;
}

/// The page's buttons: [main] across the row and [side] after it, each with its label when
/// there's room and only its icon when not. In the iOS style, the main one is a capsule and the
/// rest share a glass one, as Apple's toolbars.
class TitleButtons extends StatelessWidget {
  const TitleButtons({super.key, required this.main, this.side = const [], this.floating = false});
  final Widget main;
  final List<TitleButton> side;

  /// Whether they float over the page: their glass blurs what passes under it, and they keep to one
  /// row, those with no room in a menu.
  final bool floating;

  /// Those of [side] that fit beside a main button at least [least] wide, each taking [each];
  /// the others in a menu.
  List<TitleButton> _fitting(BuildContext context, double room, {required double each, required double least}) {
    final n = math.max(1, (room - least) ~/ each);
    if (!floating || side.length <= n) return side;
    final more = side.sublist(n - 1);
    return [
      ...side.take(n - 1),
      TitleButton(Icon(moreIcon(context)), tr('More'), (at) => showActions(at, [
            for (final b in more)
              MenuAct(b.label, b.onTap == null ? null : () => b.onTap!(at), icon: switch (b.icon) { Icon(:final icon) => icon, _ => null }),
          ])),
    ];
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final ios = iosStyle(context), p = Palette(context);
        if (ios) {
          final side = _fitting(context, box.maxWidth, each: Glass.toolbar, least: 150);
          final group = side.isEmpty
              ? null
              : GlassGroup([
                  for (final b in side)
                    Builder(
                      builder: (at) => Tooltip(
                      message: b.label,
                      child: Semantics(
                        button: true,
                        label: b.label,
                        excludeSemantics: true,
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: b.onTap == null ? null : () => b.onTap!(at),
                          child: SizedBox.square(
                              dimension: Glass.toolbar,
                              child: Center(child: IconTheme.merge(data: IconThemeData(color: b.on ? p.s.primary : null), child: b.icon))),
                        ),
                      ),
                    ),
                    ),
                ], size: Glass.toolbar, blur: floating);
          final mainCapsule = FilledButtonTheme(
              data: FilledButtonThemeData(
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(Glass.toolbar), shape: const StadiumBorder())),
              child: main);
          if (!floating && group != null && box.maxWidth - side.length * Glass.toolbar < 160) {
            return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              mainCapsule,
              const SizedBox(height: Gaps.min),
              Center(child: group),
            ]);
          }
          return Row(children: [Expanded(child: mainCapsule), if (group != null) ...[const SizedBox(width: Gaps.min), group]]);
        }
        final style = Theme.of(context).textTheme.labelLarge;
        // A button with an icon: 16 before it, the icon, 8, the label, then 24.
        double width(String s) => 16 + 20 + 8 + measureText(context, s, style).width + 24;
        final labelled = this.side.fold(220.0, (w, b) => w + Gaps.min + width(b.label)) <= box.maxWidth;
        final side = labelled ? this.side : _fitting(context, box.maxWidth, each: 60, least: 140);
        final mainButton = FilledButtonTheme(
            data: FilledButtonThemeData(
                style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(52), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.lg)))),
            child: main);
        // Too narrow for the main button beside the others' icons (a small phone, a large app
        // size): it gets the row to itself.
        if (!floating && !labelled && box.maxWidth - side.length * 60 < 160) {
          return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            mainButton,
            const SizedBox(height: Gaps.min),
            Row(children: [for (final (i, b) in side.indexed) ...[if (i > 0) const SizedBox(width: Gaps.min), Expanded(child: _side(context, b, false))]]),
          ]);
        }
        return Row(children: [
          Expanded(child: mainButton),
          for (final b in side) ...[const SizedBox(width: Gaps.min), _side(context, b, labelled)],
        ]);
      });

  Widget _side(BuildContext context, TitleButton b, bool labelled) => Builder(builder: (at) => _sideAt(at, b, labelled));

  Widget _sideAt(BuildContext context, TitleButton b, bool labelled) {
    final p = Palette(context);
    final onTap = b.onTap == null ? null : () => b.onTap!(context);
    final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.lg));
    final colors = b.on
        ? FilledButton.styleFrom(backgroundColor: p.s.primaryContainer, foregroundColor: p.s.onPrimaryContainer)
        : FilledButton.styleFrom(backgroundColor: p.s.surfaceContainerHighest, foregroundColor: p.s.onSurface);
    if (labelled) {
      return FilledButton.icon(
        style: colors.merge(FilledButton.styleFrom(minimumSize: const Size(0, 52), shape: shape)),
        icon: IconTheme.merge(data: const IconThemeData(size: 20), child: b.icon),
        label: Text(b.label),
        onPressed: onTap,
      );
    }
    return Tooltip(
      message: b.label,
      child: Semantics(
        button: true,
        label: b.label,
        excludeSemantics: true,
        child: FilledButton(
          style: colors.merge(FilledButton.styleFrom(minimumSize: const Size(52, 52), padding: EdgeInsets.zero, shape: shape)),
          onPressed: onTap,
          child: b.icon,
        ),
      ),
    );
  }
}

/// A count short enough for a figure: 950, 12.3k, 4.1M.
String shortCount(int n) => n < 1000
    ? '$n'
    : n < 1000000
        ? '${(n / 1000).toStringAsFixed(n < 10000 ? 1 : 0)}k'
        : '${(n / 1000000).toStringAsFixed(1)}M';

class _Never implements Listenable {
  const _Never();
  @override
  void addListener(VoidCallback listener) {}
  @override
  void removeListener(VoidCallback listener) {}
}
