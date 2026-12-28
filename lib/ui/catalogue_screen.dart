import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/app.dart';
import '../core/blacklist.dart';
import '../core/catalogue.dart';
import '../core/catalogue_session.dart';
import '../core/l10n.dart';
import 'beside.dart' show Pick;
import 'catalogue_title_screen.dart';
import 'gallery_card.dart' show blurredCover;
import 'kit/kit.dart';
import 'navigation.dart';
import 'picked_title.dart' show PickList;
import 'tokens.dart';
import 'widgets.dart';

/// What a tab is called: the name the user gave it, or its sort's followed by the first of what
/// narrows it and how many more, so two tabs on one sort read apart.
String catalogueTabName(CatalogueTab t) {
  if (t.name.trim().isNotEmpty) return t.name.trim();
  final q = t.query;
  final parts = [
    if (q.text.trim().isNotEmpty) '“${q.text.trim()}”',
    ...q.types.map(typeName),
    ...q.genres.map(genreName),
    ...q.genresNot.map((g) => '−${genreName(g)}'),
    ...q.tags,
    ...q.authors,
    ...q.statuses.map(statusName),
    ...q.ratings.map(ratingName),
    ...q.languages,
    if (q.yearFrom case final from?) q.yearTo == null ? '≥$from' : '$from–${q.yearTo}' else if (q.yearTo case final to?) '≤$to',
  ];
  final more = parts.length - 2;
  return [sortName(q.sort), ...parts.take(2)].join(' · ') + (more > 0 ? ' +$more' : '');
}

String sortName(CatalogueSort s) => switch (s) {
      CatalogueSort.trendingWeek => tr('Trending this week'),
      CatalogueSort.trendingMonth => tr('Trending this month'),
      CatalogueSort.popular => tr('Popular all time'),
      CatalogueSort.topRated => tr('Top rated'),
      CatalogueSort.latestUpdates => tr('Latest updates'),
      CatalogueSort.newSeries => tr('New series'),
      CatalogueSort.az => tr('A–Z'),
      CatalogueSort.relevance => tr('Best match'),
    };

String typeName(String t) => switch (t) {
      'manga' => tr('Manga'),
      'manhwa' => tr('Manhwa'),
      'manhua' => tr('Manhua'),
      _ => t,
    };

String statusName(String s) => switch (s) {
      'releasing' => tr('Releasing'),
      'completed' => tr('Completed'),
      'hiatus' => tr('On hiatus'),
      'cancelled' => tr('Cancelled'),
      'upcoming' => tr('Upcoming'),
      _ => s,
    };

String ratingName(String r) => switch (r) {
      'safe' => tr('Safe'),
      'suggestive' => tr('Suggestive'),
      'erotica' => tr('Erotica'),
      'pornographic' => tr('Pornographic'),
      _ => r,
    };

/// A genre's name; one MangaBaka adds later shows as it comes.
String genreName(String g) => switch (g) {
      'action' => tr('Action'),
      'adult' => tr('Adult'),
      'adventure' => tr('Adventure'),
      'avant_garde' => tr('Avant-garde'),
      'award_winning' => tr('Award winning'),
      'boys_love' => tr('Boys\' love'),
      'comedy' => tr('Comedy'),
      'doujinshi' => tr('Doujinshi'),
      'drama' => tr('Drama'),
      'ecchi' => tr('Ecchi'),
      'erotica' => tr('Erotica'),
      'fantasy' => tr('Fantasy'),
      'gender_bender' => tr('Gender bender'),
      'girls_love' => tr('Girls\' love'),
      'gourmet' => tr('Gourmet'),
      'harem' => tr('Harem'),
      'hentai' => tr('Hentai'),
      'historical' => tr('Historical'),
      'horror' => tr('Horror'),
      'josei' => tr('Josei'),
      'lolicon' => tr('Lolicon'),
      'mahou_shoujo' => tr('Magical girl'),
      'martial_arts' => tr('Martial arts'),
      'mature' => tr('Mature'),
      'mecha' => tr('Mecha'),
      'music' => tr('Music'),
      'mystery' => tr('Mystery'),
      'psychological' => tr('Psychological'),
      'romance' => tr('Romance'),
      'school_life' => tr('School life'),
      'sci-fi' => tr('Sci-fi'),
      'seinen' => tr('Seinen'),
      'shotacon' => tr('Shotacon'),
      'shoujo' => tr('Shoujo'),
      'shoujo_ai' => tr('Shoujo ai'),
      'shounen' => tr('Shounen'),
      'shounen_ai' => tr('Shounen ai'),
      'slice_of_life' => tr('Slice of life'),
      'smut' => tr('Smut'),
      'sports' => tr('Sports'),
      'supernatural' => tr('Supernatural'),
      'suspense' => tr('Suspense'),
      'thriller' => tr('Thriller'),
      'tragedy' => tr('Tragedy'),
      'yaoi' => tr('Yaoi'),
      'yuri' => tr('Yuri'),
      _ => g.replaceAll('_', ' '),
    };

/// The name a catalogue title is shown by: its English one unless Settings › Browse says the
/// original.
String catalogueName(CatalogueTitle t) => t.english.isEmpty || app.settings.s('catalogue.names') == 'original' ? t.title : t.english;

/// The muted credit MangaBaka asks for wherever its data shows.
class CatalogueCredit extends StatelessWidget {
  const CatalogueCredit({super.key});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Center(
          child: TextButton(
            style: TextButton.styleFrom(foregroundColor: Palette(context).muted, textStyle: Theme.of(context).textTheme.bodySmall),
            onPressed: () => launchUrl(mangaBakaSite, mode: LaunchMode.externalApplication),
            child: Text(tr('Data: MangaBaka')),
          ),
        ),
      );
}

/// One catalogue view, endless: a page is asked for as the end nears, and adding it builds only
/// its own tiles. The tiles already shown are the same widgets, so nothing else rebuilds; covers
/// are fetched at the width they're drawn at.
class CatalogueGrid extends StatefulWidget {
  const CatalogueGrid(this.query, {super.key, this.header});
  final CatalogueQuery query;
  final Widget? header;
  @override
  State<CatalogueGrid> createState() => _CatalogueGridState();
}

class _CatalogueGridState extends State<CatalogueGrid> with AutomaticKeepAliveClientMixin {
  late CatalogueSession session = _start();
  final scroll = ScrollController();

  /// Built tiles by title id, kept while the grid's look stays the same.
  final _tiles = <int, Widget>{};
  Object? _look;

  @override
  bool get wantKeepAlive => true;

  CatalogueSession _start() => CatalogueSession(app.catalogue, widget.query, settings: app.settings)..more();

  @override
  void initState() {
    super.initState();
    scroll.addListener(_near);
    session.part(CatalogueSession.countPart).addListener(_afterPage);
    nav.refreshSignal.addListener(_onRefresh);
    nav.topSignal.addListener(_toTop);
  }

  @override
  void dispose() {
    nav.refreshSignal.removeListener(_onRefresh);
    nav.topSignal.removeListener(_toTop);
    session.dispose();
    scroll.dispose();
    super.dispose();
  }

  bool get _onScreen => TickerMode.valuesOf(context).enabled && (ModalRoute.of(context)?.isCurrent ?? true);

  void _onRefresh() {
    if (!_onScreen) return;
    session.dispose();
    setState(() {
      _tiles.clear();
      session = _start();
      session.part(CatalogueSession.countPart).addListener(_afterPage);
    });
  }

  void _toTop() {
    if (_onScreen && scroll.hasClients) Motion.scroll(scroll, 0);
  }

  /// A page that left the screen unfilled asks for the next one.
  void _afterPage() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _near();
      });

  void _near() {
    if (!scroll.hasClients || session.loading || session.end || session.error != null) return;
    if (scroll.position.extentAfter < 1600) session.more();
  }

  Widget _tile(CatalogueTitle t, int coverPx, Pick? pick) =>
      _tiles[t.id] ??= RepaintBoundary(key: ValueKey(t.id), child: CatalogueTile(t, coverPx: coverPx, verdict: session.verdictOf(t), pick: pick));

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Watch(
      on: [app.settings.part('grid.'), app.settings.part('ui.layout'), app.settings.part('catalogue.names'), session.part(CatalogueSession.countPart)],
      builder: (context, _) {
        final s = app.settings, desk = isDesktop(context);
        final gap = s.d('grid.gap') + (desk ? 4 : 0), w = coverWidth(context);
        final layout = GridLayout.covers(context);
        final edge = desk ? 24.0 : gap.clamp(2.0, 32.0);
        final count = session.count, pick = PickList.of(context);
        if (count > 0) pick?.offer(session.at(0).key, session.at(0));
        return CustomScrollView(
          controller: scroll,
          slivers: [
            if (widget.header != null) SliverToBoxAdapter(child: widget.header),
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: edge, vertical: desk ? 16 : edge),
              sliver: SliverWidthBuilder(builder: (c, width) {
                final cols = ((width + gap) / (w + gap)).round().clamp(1, 40);
                final cell = (width - gap * (cols - 1)) / cols;
                final px = (cell * MediaQuery.devicePixelRatioOf(c)).ceil();
                final look = (px, layout, s.d('grid.aspect'), s.i('grid.titleLines'), s.d('grid.radius'), s.b('grid.badgeLibrary'), s.s('catalogue.names'), session.refiltered, pick);
                if (look != _look) {
                  _look = look;
                  _tiles.clear();
                }
                return SliverGrid.builder(
                  gridDelegate: CoverGridDelegate.of(
                    c,
                    count: count,
                    columns: cols,
                    gap: gap,
                    height: GridLayout.heightOf(c, layout, cell),
                  ),
                  itemCount: count,
                  itemBuilder: (_, i) => _tile(session.at(i), px, pick),
                );
              }),
            ),
            SliverToBoxAdapter(child: _Footer(session)),
            SliverToBoxAdapter(child: SizedBox(height: BarRoom.of(context))),
          ],
        );
      },
    );
  }
}

/// Loading, an error with Retry, or how the list ends; rebuilt alone.
class _Footer extends StatelessWidget {
  const _Footer(this.session);
  final CatalogueSession session;
  @override
  Widget build(BuildContext context) => Watch(
        on: [session.part(CatalogueSession.statePart), session.part(CatalogueSession.countPart)],
        builder: (context, _) {
          final p = Palette(context);
          final empty = session.count == 0;
          return Padding(
            padding: EdgeInsets.fromLTRB(24, empty ? 48 : 8, 24, 8),
            child: Column(children: [
              if (session.loading)
                const Padding(padding: EdgeInsets.all(12), child: Spinner())
              else if (session.error case final e?) ...[
                if (empty) Icon(Icons.cloud_off, size: 44, color: p.s.outline),
                const SizedBox(height: 8),
                Text('$e', textAlign: TextAlign.center, style: TextStyle(color: empty ? null : p.s.error)),
                const SizedBox(height: 8),
                FilledButton.tonal(onPressed: session.retry, child: Text(tr('Retry'))),
              ] else if (session.limited)
                Text(tr('Narrow the filters to see more'), textAlign: TextAlign.center, style: TextStyle(color: p.muted))
              else if (empty && session.end)
                Text(session.hidden > 0 ? tr('Only titles your filters hide') : tr('Nothing found'),
                    textAlign: TextAlign.center, style: TextStyle(color: p.muted)),
              const CatalogueCredit(),
            ]),
          );
        },
      );
}

/// A catalogue title's cover and name. Built once per title: everything it shows is fixed when
/// it's made, apart from the "In library" mark, which follows the library on its own.
class CatalogueTile extends StatelessWidget {
  const CatalogueTile(this.title, {super.key, required this.coverPx, this.verdict, this.pick});
  final CatalogueTitle title;
  final int coverPx;
  final BlAction? verdict;

  /// Where a click shows it, on a wide desktop; a double one opens its page.
  final Pick? pick;

  @override
  Widget build(BuildContext context) {
    final s = app.settings, layout = GridLayout.covers(context), p = Palette(context), text = Theme.of(context).textTheme;
    final blurred = verdict == BlAction.blur;
    final url = title.coverAt(coverPx);
    Widget cover = ColoredBox(
      color: p.raised,
      child: url.isEmpty
          ? const NoCover()
          : CoverImage(
              BoxImage.of(context, AppImage.url(url), Size(coverPx / MediaQuery.devicePixelRatioOf(context),
                  coverPx / MediaQuery.devicePixelRatioOf(context) / s.d('grid.aspect')), BoxFit.cover),
              colorKey: title.key,
              fit: BoxFit.cover,
              filterQuality: FilterQuality.medium,
              errorBuilder: (_, _, _) => const NoCover()),
    );
    if (blurred) cover = blurredCover(cover);
    final name = blurred ? tr('Blurred by your filters') : catalogueName(title);
    final lines = s.i('grid.titleLines');
    Widget body = Stack(fit: StackFit.expand, children: [
      if (layout == 'overlay')
        TitledCover(cover: cover, title: TitleText(name, maxLines: lines, style: text.bodySmall?.copyWith(color: Colors.white, fontWeight: FontWeight.w600)))
      else
        cover,
      if (s.b('grid.badgeLibrary')) Positioned(top: 2, right: 6, child: _InLibraryMark(title.key)),
    ]);
    if (layout == 'cover') {
      body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(child: body),
        SizedBox(
          height: captionHeight(context),
          child: Padding(
              padding: const EdgeInsets.fromLTRB(9, 7, 9, 0),
              child: TitleText(name, maxLines: lines, style: text.bodySmall?.copyWith(color: p.s.onSurface, height: 1.35))),
        ),
      ]);
    }
    if (verdict == BlAction.dim) body = Opacity(opacity: s.d('bl.dim'), child: body);
    return Semantics(
      label: name,
      button: true,
      child: Material(
        color: p.card,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(s.d('grid.radius'))),
        child: pick == null ? InkWell(onTap: () => openCatalogueTitle(context, title), child: body) : _Pickable(title, pick!, child: body),
      ),
    );
  }
}

/// [child] clicked to show [title] beside the grid, outlined while it is.
class _Pickable extends StatefulWidget {
  const _Pickable(this.title, this.pick, {required this.child});
  final CatalogueTitle title;
  final Pick pick;
  final Widget child;
  @override
  State<_Pickable> createState() => _PickableState();
}

class _PickableState extends State<_Pickable> {
  final _node = FocusNode();
  late bool _on = widget.pick.key == widget.title.key;

  @override
  void initState() {
    super.initState();
    widget.pick.addListener(_check);
  }

  @override
  void dispose() {
    widget.pick.removeListener(_check);
    _node.dispose();
    super.dispose();
  }

  void _check() {
    if ((widget.pick.key == widget.title.key) != _on) setState(() => _on = !_on);
  }

  void _open() => openCatalogueTitle(context, widget.title);

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.enter): _open,
          const SingleActivator(LogicalKeyboardKey.numpadEnter): _open,
        },
        child: InkWell(
          focusNode: _node,
          onTap: () {
            _node.requestFocus();
            if (widget.pick.click(widget.title.key, widget.title)) _open();
          },
          onFocusChange: (on) => on ? widget.pick.show(widget.title.key, widget.title) : null,
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(app.settings.d('grid.radius')),
              border: _on ? Border.all(color: Palette(context).s.primary, width: 2.5) : null,
            ),
            child: widget.child,
          ),
        ),
      );
}

/// The bookmark on a tile whose title is in the library, rebuilt only when that flips.
class _InLibraryMark extends StatefulWidget {
  const _InLibraryMark(this.catalogueKey);
  final String catalogueKey;
  @override
  State<_InLibraryMark> createState() => _InLibraryMarkState();
}

class _InLibraryMarkState extends State<_InLibraryMark> {
  final _shelf = app.shelf;
  late bool _in = _shelf.hasCatalogue(widget.catalogueKey);

  @override
  void initState() {
    super.initState();
    _shelf.addListener(_check);
  }

  @override
  void dispose() {
    _shelf.removeListener(_check);
    super.dispose();
  }

  void _check() {
    if (_shelf.hasCatalogue(widget.catalogueKey) != _in) setState(() => _in = !_in);
  }

  @override
  Widget build(BuildContext context) => !_in
      ? const SizedBox.shrink()
      : Tooltip(
          message: tr('In your library'),
          child: Container(
            margin: const EdgeInsets.only(top: 4),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(color: Colors.black.withValues(alpha: .78), borderRadius: BorderRadius.circular(Radii.xs)),
            child: const Icon(Icons.bookmark, size: 14, color: Colors.white),
          ),
        );
}

/// The filter row above a catalogue tab's titles: what narrows it, and a button to change that.
class CatalogueFilterBar extends StatelessWidget {
  const CatalogueFilterBar(this.index, {super.key});

  /// Which of the catalogue's tabs.
  final int index;

  @override
  Widget build(BuildContext context) {
    final tabs = app.settings.catalogueTabs;
    if (index >= tabs.length) return const SizedBox.shrink();
    final t = tabs[index], n = t.query.narrowing;
    final edge = isDesktop(context) ? 24.0 : 12.0;
    return Padding(
      padding: EdgeInsets.fromLTRB(edge, 8, edge, 0),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: [
          TextButton.icon(
            icon: const Icon(Icons.filter_list, size: 18),
            label: Text(n == 0 ? tr('Filters') : tr('Filters ({n})', {'n': n})),
            onPressed: () => editCatalogueTab(context, index),
          ),
        ]),
      ),
    );
  }
}

/// The tab [index]'s genre, type and every other filter, for the bar of a desktop page, in [room]:
/// what doesn't fit is only in the last.
List<Widget> catalogueFilters(BuildContext context, int index, double room) {
  final t = app.settings.catalogueTabs[index], q = t.query, n = q.narrowing;
  final tabs = app.settings.catalogueTabs;
  void set(CatalogueQuery to) => app.settings.editCatalogueTabs(tabs, [...tabs]..[index] = CatalogueTab(t.name, to));
  String label(String name, Iterable<String> on) => on.isEmpty ? name : on.length == 1 ? on.single : '$name  ${on.length}';
  final genre = label(tr('Genre'), [...q.genres.map(genreName), ...q.genresNot.map((g) => '−${genreName(g)}')]), type = label(tr('Type'), q.types.map(typeName));
  final style = Theme.of(context).textTheme.labelLarge;
  double widthOf(String s) => measureText(context, s, style).width + 66;
  final all = n == 0 ? tr('Filters') : tr('Filters ({n})', {'n': n});
  var left = room - 48;
  bool fits(String s) => (left -= widthOf(s)) >= 0;
  return [
    if (fits(genre))
      MenuButton(Icons.category_outlined, tr('Genre'), label: genre, () => [
            MenuAct(tr('All'), () => set(q.copyWith(genres: {}, genresNot: {})), checked: q.genres.isEmpty && q.genresNot.isEmpty),
            const MenuAct.divider(),
            for (final g in catalogueGenres) MenuAct(genreName(g), () => set(q.copyWith(genres: {g}, genresNot: {})), checked: q.genres.contains(g)),
          ]),
    if (fits(type))
      MenuButton(Icons.auto_stories_outlined, tr('Type'), label: type, () => [
            MenuAct(tr('All'), () => set(q.copyWith(types: {})), checked: q.types.isEmpty),
            const MenuAct.divider(),
            for (final x in catalogueTypes) MenuAct(typeName(x), () => set(q.copyWith(types: {x})), checked: q.types.contains(x)),
          ]),
    IconButton(
        tooltip: all,
        icon: Badge(isLabelVisible: n > 0, label: Text('$n'), child: const Icon(Icons.tune, size: 20)),
        onPressed: () => editCatalogueTab(context, index)),
  ];
}

/// Edits the catalogue tab [index] in place.
Future<void> editCatalogueTab(BuildContext context, int index) async {
  final tabs = app.settings.catalogueTabs;
  final r = await editCatalogueQuery(context, tabs[index]);
  if (r == null) return;
  app.settings.editCatalogueTabs(tabs, [...tabs]..[index] = r);
}

/// A new catalogue tab, shown once it's made.
Future<void> addCatalogueTab(BuildContext context, {CatalogueQuery query = const CatalogueQuery(), String name = ''}) async {
  final r = await editCatalogueQuery(context, CatalogueTab(name, query), adding: true);
  if (r == null) return;
  app.settings.catalogueTabs = [...app.settings.catalogueTabs, r];
  nav.homeTab.value = Navigation.catalogueTab(app.settings.catalogueTabs.length - 1);
  nav.go('home');
}

List<MenuAct> catalogueTabActions(BuildContext context, int i) {
  final s = app.settings, tabs = s.catalogueTabs;
  if (i >= tabs.length) return const [];
  final t = tabs[i];
  void move(int d) {
    s.editCatalogueTabs(tabs, [...tabs]
      ..removeAt(i)
      ..insert(i + d, t));
    if (nav.homeTab.value == Navigation.catalogueTab(i)) nav.homeTab.value = Navigation.catalogueTab(i + d);
  }

  return [
    MenuAct.header(catalogueTabName(t)),
    MenuAct(tr('Filters…'), () => editCatalogueTab(context, i), icon: Icons.filter_list),
    MenuAct(tr('Duplicate'), () => s.editCatalogueTabs(tabs, [...tabs]..insert(i + 1, CatalogueTab.fromJson(t.toJson()))), icon: Icons.control_point_duplicate),
    MenuAct(tr('Move left'), i == 0 ? null : () => move(-1), icon: Icons.arrow_back),
    MenuAct(tr('Move right'), i == tabs.length - 1 ? null : () => move(1), icon: Icons.arrow_forward),
    MenuAct(tr('New catalogue tab…'), () => addCatalogueTab(context), icon: Icons.add),
    const MenuAct.divider(),
    MenuAct(tr('Reset catalogue tabs'), () {
      s.catalogueTabs = defaultCatalogueTabs;
      toast(context, tr('Catalogue tabs reset'), undo: () => s.editCatalogueTabs(defaultCatalogueTabs, tabs));
    }, icon: Icons.restart_alt, danger: true),
    MenuAct(tr('Remove'), tabs.length < 2 ? null : () {
      final after = [...tabs]..removeAt(i);
      s.editCatalogueTabs(tabs, after);
      toast(context, tr('“{name}” removed', {'name': catalogueTabName(t)}), undo: () => s.editCatalogueTabs(after, tabs));
    }, icon: Icons.delete_outline, danger: true),
  ];
}

/// The sort, filters and name of a catalogue tab; null when closed without saving.
Future<CatalogueTab?> editCatalogueQuery(BuildContext context, CatalogueTab t, {bool adding = false}) {
  final w = _CatalogueEditor(t, adding: adding);
  return isDesktop(context)
      ? showDialog<CatalogueTab>(
          animationStyle: Motion.popup,
          context: context,
          builder: (_) => Dialog(
              clipBehavior: Clip.antiAlias, child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 680, maxHeight: 760), child: w)))
      : showPanel<CatalogueTab>(context, builder: (_) => w);
}

class _CatalogueEditor extends StatefulWidget {
  const _CatalogueEditor(this.tab, {required this.adding});
  final CatalogueTab tab;
  final bool adding;
  @override
  State<_CatalogueEditor> createState() => _CatalogueEditorState();
}

class _CatalogueEditorState extends State<_CatalogueEditor> {
  late var q = widget.tab.query;
  late final name = TextEditingController(text: widget.tab.name);
  late final languages = TextEditingController(text: q.languages.join(', '));
  late final from = TextEditingController(text: q.yearFrom?.toString() ?? '');
  late final to = TextEditingController(text: q.yearTo?.toString() ?? '');
  var gen = 0;

  @override
  void dispose() {
    name.dispose();
    languages.dispose();
    from.dispose();
    to.dispose();
    super.dispose();
  }

  Widget _label(String s) => Padding(
        padding: const EdgeInsets.only(top: 18, bottom: 6),
        child: Text(s, style: Theme.of(context).textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700)),
      );

  Widget _chips<T>(List<T> all, String Function(T) label, bool Function(T) on, void Function(T, bool) set) =>
      Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: [
        for (final x in all) FilterChip(showCheckmark: false, label: Text(label(x)), selected: on(x), onSelected: (v) => setState(() => set(x, v))),
      ]);

  Set<String> _toggle(Set<String> s, String x, bool on) => on ? {...s, x} : ({...s}..remove(x));

  CatalogueQuery _read() => q.copyWith(
        languages: {for (final l in languages.text.split(RegExp(r'[,\s]+'))) if (l.trim().isNotEmpty) l.trim().toLowerCase()},
        yearFrom: () => int.tryParse(from.text.trim()),
        yearTo: () => int.tryParse(to.text.trim()),
      );

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), touch = !isDesktop(context);
    // Tapping a genre cycles: shown only with it, never with it, either.
    Widget genre(String g) {
      final wanted = q.genres.contains(g), unwanted = q.genresNot.contains(g);
      return FilterChip(
        showCheckmark: false,
        label: Text(genreName(g)),
        selected: wanted || unwanted,
        selectedColor: unwanted ? p.s.errorContainer : null,
        labelStyle: unwanted ? TextStyle(color: p.s.onErrorContainer, decoration: TextDecoration.lineThrough) : null,
        tooltip: wanted ? tr('Only with it') : unwanted ? tr('Never with it') : null,
        onSelected: (_) => setState(() => q = wanted
            ? q.copyWith(genres: _toggle(q.genres, g, false), genresNot: _toggle(q.genresNot, g, true))
            : unwanted
                ? q.copyWith(genresNot: _toggle(q.genresNot, g, false))
                : q.copyWith(genres: _toggle(q.genres, g, true))),
      );
    }

    return Scaffold(
      backgroundColor: touch ? p.sidebar : p.card,
      body: SafeArea(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Container(
            padding: const EdgeInsets.fromLTRB(20, 10, 12, 10),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.border))),
            child: Row(children: [
              Expanded(
                  child: Text(widget.adding ? tr('New catalogue tab') : tr('Edit tab'),
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700))),
              TextButton(
                  onPressed: () => setState(() {
                        q = CatalogueQuery(sort: q.sort);
                        languages.clear();
                        from.clear();
                        to.clear();
                        gen++;
                      }),
                  child: Text(tr('Reset'))),
              IconButton(tooltip: tr('Close'), icon: const Icon(Icons.close, size: 20), onPressed: () => Navigator.pop(context)),
            ]),
          ),
          Expanded(
            child: SingleChildScrollView(
              key: ValueKey(gen),
              padding: const EdgeInsets.all(20),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                _label(tr('Name')),
                TextField(controller: name, decoration: InputDecoration(hintText: catalogueTabName(CatalogueTab('', q)))),
                _label(tr('Sort')),
                Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: [
                  for (final s in CatalogueSort.values)
                    if (s != CatalogueSort.relevance || q.sort == s || q.text.trim().isNotEmpty)
                    ChoiceChip(label: Text(sortName(s)), selected: q.sort == s, onSelected: (_) => setState(() => q = q.copyWith(sort: s))),
                ]),
                _label(tr('Type')),
                _chips(catalogueTypes, typeName, q.types.contains, (x, on) => q = q.copyWith(types: _toggle(q.types, x, on))),
                _label(tr('Status')),
                _chips(catalogueStatuses, statusName, q.statuses.contains, (x, on) => q = q.copyWith(statuses: _toggle(q.statuses, x, on))),
                _label(tr('Content rating')),
                _chips(catalogueRatings, ratingName, q.ratings.contains, (x, on) => q = q.copyWith(ratings: _toggle(q.ratings, x, on))),
                _label(tr('Genres')),
                Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: [for (final g in catalogueGenres) genre(g)]),
                if (q.tags.isNotEmpty || q.authors.isNotEmpty) ...[
                  _label(tr('Tags and people')),
                  Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: [
                    for (final t in q.tags)
                      InputChip(label: Text(t), onDeleted: () => setState(() => q = q.copyWith(tags: _toggle(q.tags, t, false)))),
                    for (final a in q.authors)
                      InputChip(
                          avatar: const Icon(Icons.person_outline, size: 16),
                          label: Text(a),
                          onDeleted: () => setState(() => q = q.copyWith(authors: _toggle(q.authors, a, false)))),
                  ]),
                ],
                _label(tr('Year')),
                Row(children: [
                  Expanded(child: TextField(controller: from, keyboardType: TextInputType.number, decoration: InputDecoration(hintText: tr('From')))),
                  const SizedBox(width: 12),
                  Expanded(child: TextField(controller: to, keyboardType: TextInputType.number, decoration: InputDecoration(hintText: tr('To')))),
                ]),
                _label(tr('Out in these languages')),
                TextField(controller: languages, decoration: InputDecoration(hintText: 'en, es, pt-br', helperText: tr('Empty: all'))),
              ]),
            ),
          ),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(border: Border(top: BorderSide(color: p.border))),
            child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              if (!touch) ...[
                TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
                const SizedBox(width: 8),
              ],
              Expanded(
                flex: touch ? 1 : 0,
                child: FilledButton(
                    style: touch ? FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)) : null,
                    onPressed: () => Navigator.pop(context, CatalogueTab(name.text.trim(), _read())),
                    child: Text(widget.adding ? tr('Create') : tr('Save'))),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}
