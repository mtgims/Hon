import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/catalogue.dart';
import '../core/compare_session.dart';
import '../core/l10n.dart';
import '../core/models.dart';
import '../core/settings.dart' show Settings;
import '../core/versions.dart';
import '../core/work.dart';
import 'best_versions.dart';
import 'catalogue_screen.dart';
import 'chapters.dart' show readLabel;
import 'detail_screen.dart' show ReadLabel;
import 'gallery_card.dart';
import 'kit/kit.dart';
import 'picked_title.dart' show BrowseBeside;
import 'shelf_ui.dart';
import 'title_page.dart';
import 'tokens.dart';
import 'widgets.dart';

void openCatalogueTitle(BuildContext context, CatalogueTitle t) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => CatalogueTitleScreen(t)));

/// A catalogue title: what the catalogue says of it at once, and its copies on the user's sources
/// as they're found, the best first, by every name the catalogue knows it by.
class CatalogueTitleScreen extends StatefulWidget {
  const CatalogueTitleScreen(this.title, {super.key});
  final CatalogueTitle title;
  @override
  State<CatalogueTitleScreen> createState() => _CatalogueTitleScreenState();
}

class _CatalogueTitleScreenState extends State<CatalogueTitleScreen> {
  late final CompareSession session;
  final _stop = Stop();
  late final Future<List<CatalogueTitle>> similar =
      app.catalogue.similar(widget.title.id, stop: _stop).catchError((Object _) => const <CatalogueTitle>[]);
  var _namesOpen = false;

  CatalogueTitle get t => widget.title;

  @override
  void initState() {
    super.initState();
    session = CompareSession(widget.title.seed,
        copies: app.copies, own: false, away: app.persist, batch: app.persist ? const Duration(milliseconds: 100) : Duration.zero)
      ..start();
  }

  @override
  void dispose() {
    _stop.stop();
    session.dispose();
    super.dispose();
  }

  /// The copy the buttons are for: the library's, else the one read last, else the best. The best
  /// can change with every source that answers.
  Gallery? get _copy {
    final found = [for (final (g, _) in session.compared?.ranked ?? const <(Gallery, VersionStats)>[]) g];
    if (app.shelf.fromCatalogue(t.key) case final mine?) {
      return found.where((g) => g.seriesKey == mine.seriesKey).firstOrNull ?? mine;
    }
    if (found.where(app.shelf.contains).firstOrNull case final mine?) return mine;
    Gallery? last;
    DateTime? at;
    for (final g in found) {
      final read = app.history.lastReadIn(g.seriesKey);
      if (read != null && (at == null || read.isAfter(at))) (last, at) = (g, read);
    }
    return last ?? found.firstOrNull;
  }

  Future<void> _add(Gallery g) async {
    g.catalogue = t.key;
    await addToLibrary(context, [g], tell: false);
  }

  // Only the buttons and the copies follow the search: the rest is built once, so the 100s of
  // sources answering don't rebuild the header, chips and synopsis each time.
  @override
  Widget build(BuildContext context) => Watch(
      on: [for (final k in const ['ui.layout', 'ui.columns', 'grid.', 'catalogue.names', 'detail.', 'theme.']) app.settings.part(k)],
      builder: (context, _) => _build(context));

  Widget _onSearch(Widget Function(BuildContext) build) => Watch(
      on: [session, app.shelf, for (final k in const ['versions.', Settings.chapterPart, 'browse.languages']) app.settings.part(k)],
      builder: (context, _) => build(context));

  Widget _build(BuildContext context) {
    final name = catalogueName(t);
    final others = [for (final n in t.names) if (n.title != name) n];
    final chapters = int.tryParse(t.chapters) ?? 0;
    final figures = [
      if (t.rating case final r?)
        TitleFigure((r / 20).toStringAsFixed(1), bold: (r / 20).toStringAsFixed(1), icon: Icons.star_rounded, spoken: tr('Score: {n}', {'n': (r / 20).toStringAsFixed(1)})),
      if (chapters > 0) TitleFigure(plural(chapters, '1 chapter', '{n} chapters'), bold: '$chapters'),
      if (t.year case final y?) TitleFigure('$y', bold: '$y'),
      if (others.isNotEmpty)
        TitleFigure(plural(others.length, '1 name', '{n} names'), bold: '${others.length}', onTap: () {
          setState(() => _namesOpen = true);
          _page.currentState?.show(0);
        }),
    ];
    final look = switch (app.settings.s('detail.cover')) { 'side' => CoverLook.side, 'none' => CoverLook.none, _ => CoverLook.poster };
    return CoverTheme(colors: t.cover.isEmpty ? null : (t.key, AppImage.url(t.coverAt(360))), child: Scaffold(
      body: TitlePage(
        key: _page,
        title: name,
        altTitle: name == t.title ? '' : t.title,
        cover: t.cover.isEmpty ? null : urlCover(t.coverAt),
        look: look,
        pills: [if (t.type.isNotEmpty) typeName(t.type), if (t.status.isNotEmpty) statusName(t.status)],
        people: t.authors.isEmpty && t.artists.isEmpty ? null : _People(people: [...t.authors, for (final a in t.artists) if (!t.authors.contains(a)) a], browse: _browsePerson),
        figures: figures,
        buttons: Watch(on: [app.history, app.library], builder: (context, _) => _onSearch(_buttons)),
        tabs: [
          TitleTab(tr('About'), _about),
          TitleTab(tr('Versions'), (context) => [SliverToBoxAdapter(child: _onSearch(_copies))],
              badge: () => session.compared == null ? '' : '${session.compared!.ranked.length}'),
          TitleTab(tr('Similar'), (context) => [_Similar(similar)]),
        ],
        counts: session,
      ),
    ));
  }

  final _page = GlobalKey<TitlePageState>();

  Widget _buttons(BuildContext context) {
    final copy = _copy, item = copy == null ? null : app.library.byKey[copy.key];
    final finding = copy == null && (session.searching || !session.started || session.compared?.waiting.isNotEmpty == true);
    return TitleButtons(
      main: FilledButton.icon(
        icon: finding ? const Spinner(size: 18) : const Icon(Icons.menu_book, size: 20),
        label: ReadLabel(finding ? tr('Finding copies…') : _readLabel(copy)),
        onPressed: copy == null || !canRead(copy, item) ? null : () => openReader(context, copy, item: item),
      ),
      side: [
        if (copy != null && app.shelf.contains(copy))
          TitleButton(const Icon(Icons.bookmark), tr('In library'), (at) => showActions(at, libraryActions(at, copy)), on: true)
        else
          TitleButton(const Icon(Icons.bookmark_add_outlined), tr('Add to library'), copy == null ? null : (_) => _add(copy)),
      ],
    );
  }

  /// Says where it goes on once some of [copy] was read; just that it does while its chapters
  /// aren't known here.
  static String _readLabel(Gallery? copy) {
    if (copy == null || app.history.lastReadIn(copy.seriesKey) == null) return tr('Read');
    return app.chapters.progress(copy).at == null ? tr('Continue') : readLabel(copy);
  }

  List<Widget> _about(BuildContext context) {
    final text = Theme.of(context).textTheme, p = Palette(context);
    final chips = [
      for (final g in t.genres) (genreName(g), CatalogueQuery(sort: CatalogueSort.popular, genres: {g})),
      for (final x in t.tags) (x, CatalogueQuery(sort: CatalogueSort.popular, tags: {x})),
    ];
    final name = catalogueName(t);
    final others = [for (final n in t.names) if (n.title != name) n];
    final both = [for (final a in t.authors) if (t.artists.contains(a)) a];
    Widget people(List<String> l) => _People(people: l, browse: _browsePerson);
    final rows = <(String, Widget)>[
      if (both.isNotEmpty) (tr('Story & Art'), people(both)),
      if ([for (final a in t.authors) if (!both.contains(a)) a] case final l when l.isNotEmpty) (tr('Story'), people(l)),
      if ([for (final a in t.artists) if (!both.contains(a)) a] case final l when l.isNotEmpty) (tr('Art'), people(l)),
      if (name != t.title) (tr('Original name'), SelectableText(t.title)),
      if (t.contentRating.isNotEmpty) (tr('Content rating'), Text(ratingName(t.contentRating))),
      if (others.isNotEmpty)
        (
          tr('Other names'),
          _namesOpen
              ? SelectableText(others.map((n) => n.title).join('\n'))
              : Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(Radii.sm),
                    onTap: () => setState(() => _namesOpen = true),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: Align(
                        widthFactor: 1,
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(plural(others.length, '1 other name', '{n} other names'), style: TextStyle(color: p.s.primary)),
                      ),
                    ),
                  ),
                ),
        ),
    ];
    final description = t.description.isEmpty
        ? null
        : FoldText(t.description, limit: app.settings.d('detail.aboutLength').round(), style: text.bodyMedium?.copyWith(height: 1.5));
    final tags = chips.isEmpty
        ? null
        : FoldChips(rows: app.settings.d('detail.tagRows').round(), groups: [
            ChipGroup(
              count: chips.length,
              width: (context, i) => SmallChip.widthOf(context, chips[i].$1),
              chip: (i) => SmallChip(chips[i].$1, onTap: () => _browse(chips[i].$2)),
            ),
          ]);
    final left = [?description, if (tags != null) Padding(padding: const EdgeInsets.only(top: 16), child: tags)];
    final right = [if (rows.isNotEmpty) ...[TitleHeading(tr('Details')), DetailsTable(rows)]];
    return [
      SliverToBoxAdapter(
        child: LayoutBuilder(builder: (context, box) {
          if (!aboutColumns(context, box.maxWidth) || left.isEmpty) return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [...left, ...right]);
          return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(flex: 3, child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: left)),
            const SizedBox(width: 48),
            Expanded(flex: 2, child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: right)),
          ]);
        }),
      ),
      const SliverToBoxAdapter(child: Padding(padding: EdgeInsets.only(top: 16), child: CatalogueCredit())),
    ];
  }

  void _browsePerson(String a) => _browse(CatalogueQuery(sort: CatalogueSort.popular, authors: {a}));

  void _browse(CatalogueQuery q) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => CatalogueQueryScreen(q)));

  Widget _copies(BuildContext context) {
    final gr = session.group, cmp = session.compared;
    Widget waiting(String s) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
        child: Row(children: [const Spinner(size: 14), const SizedBox(width: 8), Flexible(child: Text(s, style: RowText.help(context)))]));
    if (app.sources.isEmpty) {
      return Padding(
          padding: const EdgeInsets.all(12), child: Text(tr('Install an extension to read it.'), style: RowText.help(context)));
    }
    if (!session.started || (gr == null && session.searching)) return waiting(tr('Searching {n} sources…', {'n': session.left}));
    if (gr == null) {
      return Padding(padding: const EdgeInsets.all(12), child: Text(tr('None of your sources has it'), style: RowText.help(context)));
    }
    if (cmp == null) return waiting(tr('Comparing {n} sources…', {'n': gr.copies.length}));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final (i, (g, st)) in cmp.ranked.indexed)
        CopyRow(
          gallery: g,
          line: CopyInfo(g.source, st),
          trailing: i == 0 ? Padding(padding: const EdgeInsets.only(right: 8), child: Text(tr('Best'), style: RowText.help(context))) : null,
        ),
      for (final g in cmp.failed) CopyRow(gallery: g, line: SourceName(g.source, note: tr('Couldn\'t compare'))),
      for (final g in cmp.waiting) CopyRow(gallery: g, line: Text(tr('Loading…'), style: RowText.help(context))),
      if (session.searching && session.left > 0) waiting(tr('Searching {n} sources…', {'n': session.left})),
    ]);
  }
}

/// MangaBaka's "Similar" for a title, a grid of covers.
class _Similar extends StatelessWidget {
  const _Similar(this.similar);
  final Future<List<CatalogueTitle>> similar;
  @override
  Widget build(BuildContext context) => FutureBuilder<List<CatalogueTitle>>(
        future: similar,
        builder: (context, f) {
          final l = f.data ?? const [];
          if (f.connectionState != ConnectionState.done) {
            return const SliverToBoxAdapter(child: Padding(padding: EdgeInsets.all(24), child: Center(child: Spinner())));
          }
          if (l.isEmpty) {
            return SliverToBoxAdapter(child: EmptyState(Icons.auto_awesome_outlined, tr('Nothing similar')));
          }
          return SliverLayoutBuilder(builder: (context, c) {
            final cols = math.max(3, (c.crossAxisExtent / 150).floor());
            final w = (c.crossAxisExtent - (cols - 1) * Gaps.wide) / cols;
            final px = (w * MediaQuery.devicePixelRatioOf(context)).ceil();
            return SliverGrid.builder(
              gridDelegate: CoverGridDelegate.of(
                context,
                count: l.length,
                columns: cols,
                gap: Gaps.wide,
                height: GridLayout.heightOf(context, GridLayout.covers(context), w),
              ),
              itemCount: l.length,
              itemBuilder: (_, i) => RepaintBoundary(child: CatalogueTile(l[i], coverPx: px)),
            );
          });
        },
      );
}

/// The people who made it, in the accent: a tap shows a person's titles, or asks whose when
/// there are several.
class _People extends StatelessWidget {
  const _People({required this.people, required this.browse});
  final List<String> people;
  final void Function(String person) browse;

  /// A name that wraps only as a whole: non-breaking spaces, and a word joiner after a hyphen.
  static String _whole(String name) => name.replaceAll(' ', '\u00A0').replaceAll('-', '-\u2060');

  @override
  Widget build(BuildContext context) {
    final p = Palette(context);
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Builder(
        builder: (context) => InkWell(
          borderRadius: BorderRadius.circular(Radii.sm),
          onTap: () => people.length == 1
              ? browse(people.single)
              : showActions(context, [
                  for (final a in people) MenuAct(tr('Titles by {name}', {'name': a}), () => browse(a), icon: Icons.person_outline),
                ]),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Align(
              widthFactor: 1,
              alignment: AlignmentDirectional.centerStart,
              child: Text(people.map(_whole).join(', '),
                  style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: p.s.primary, fontWeight: FontWeight.w600)),
            ),
          ),
        ),
      ),
    );
  }
}

/// The catalogue narrowed by a genre, tag or person tapped on a title's page, with a way to keep
/// it as a tab.
class CatalogueQueryScreen extends StatelessWidget {
  const CatalogueQueryScreen(this.query, {super.key});
  final CatalogueQuery query;

  String get _name => [...query.genres.map(genreName), ...query.tags, ...query.authors].join(', ');

  @override
  Widget build(BuildContext context) => BrowseBeside(builder: (context, beside, _) => Pane(
        clear: beside,
        title: _name.isEmpty ? sortName(query.sort) : _name,
        onBack: () => Navigator.of(context).maybePop(),
        actions: [
          BarAction(Icons.add, tr('Keep as a tab'), () => addCatalogueTab(context, query: query, name: _name)),
        ],
        body: CatalogueGrid(query),
      ));
}

