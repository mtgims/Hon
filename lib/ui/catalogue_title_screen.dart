import 'dart:math' as math;

import 'package:flutter/rendering.dart';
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
import 'gallery_card.dart';
import 'kit/kit.dart';
import 'shelf_ui.dart';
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
  var _namesOpen = false, _titleOpen = false;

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

  /// The best copy, once the copies are compared.
  (Gallery, VersionStats)? get _best => session.compared?.ranked.firstOrNull;

  Future<void> _add(Gallery g) async {
    g.catalogue = t.key;
    await addToLibrary(context, [g]);
  }

  // Only the buttons and the copies follow the search: the rest is built once, so the 100s of
  // sources answering don't rebuild the header, chips and synopsis each time.
  @override
  Widget build(BuildContext context) => Watch(
      on: [for (final k in const ['ui.layout', 'grid.', 'catalogue.names', 'detail.tagRows', 'detail.aboutLength']) app.settings.part(k)],
      builder: (context, _) => _build(context));

  Widget _onSearch(Widget Function(BuildContext) build) => Watch(
      on: [session, for (final k in const ['versions.', Settings.chapterPart, 'browse.languages']) app.settings.part(k)],
      builder: (context, _) => build(context));

  Widget _build(BuildContext context) {
    final p = Palette(context), text = Theme.of(context).textTheme, desk = isDesktop(context);
    final facts = [
      if (t.type.isNotEmpty) typeName(t.type),
      if (t.status.isNotEmpty) statusName(t.status),
      if (t.year != null) '${t.year}',
      if (int.tryParse(t.chapters) case final n? when n > 0) plural(n, '1 chapter', '{n} chapters'),
    ];
    final score = t.rating == null ? '' : (t.rating! / 20).toStringAsFixed(1);
    const coverW = 132.0;
    final cover = ClipRRect(
      borderRadius: BorderRadius.circular(Radii.md),
      child: SizedBox(
        width: coverW,
        height: coverW / .7,
        child: ColoredBox(
          color: p.raised,
          child: t.cover.isEmpty
              ? Icon(Icons.image_outlined, color: p.s.outline)
              : Image(
                  image: BoxImage.of(context, AppImage.url(t.coverAt((coverW * MediaQuery.devicePixelRatioOf(context)).ceil())),
                      const Size(coverW, coverW / .7), BoxFit.cover),
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => Icon(Icons.image_outlined, color: p.s.outline)),
        ),
      ),
    );
    final titleStyle = text.titleLarge?.copyWith(fontWeight: FontWeight.w700);
    final head = Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      cover,
      const SizedBox(width: 16),
      Expanded(
        child: _BesideCover(
          cover: coverW / .7,
          minTitle: _titleOpen ? double.infinity : 2 * _lineHeight(context, titleStyle),
          title: _title(titleStyle),
          rest: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const SizedBox(height: 6),
          if (facts.isNotEmpty || score.isNotEmpty)
            DefaultTextStyle.merge(
              style: text.bodyMedium?.copyWith(color: p.muted),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (facts.isNotEmpty) Text(facts.join('  ·  ')),
                if (score.isNotEmpty)
                  Semantics(
                    label: tr('Score: {n}', {'n': score}),
                    excludeSemantics: true,
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.star_rounded, size: 16, color: p.muted),
                      Text(' $score'),
                    ]),
                  ),
              ]),
            ),
        ])),
      ),
    ]);
    final buttons = _onSearch((context) {
      final best = _best;
      final finding = best == null && (session.searching || !session.started || session.compared?.waiting.isNotEmpty == true);
      const tall = Size(0, 52);
      final read = FilledButton.icon(
        style: FilledButton.styleFrom(minimumSize: tall),
        icon: finding ? const Spinner(size: 18) : const Icon(Icons.menu_book, size: 20),
        label: Text(finding ? tr('Finding copies…') : tr('Read'), overflow: TextOverflow.ellipsis),
        onPressed: best == null ? null : () => openReader(context, best.$1),
      );
      final add = FilledButton.tonalIcon(
        style: FilledButton.styleFrom(minimumSize: tall),
        icon: const Icon(Icons.bookmark_add_outlined, size: 20),
        label: Text(tr('Add to library')),
        onPressed: best == null ? null : () => _add(best.$1),
      );
      return LayoutBuilder(builder: (context, box) {
        final style = Theme.of(context).textTheme.labelLarge, scaler = MediaQuery.textScalerOf(context);
        double label(String s) => (TextPainter(text: TextSpan(text: s, style: style), textDirection: Directionality.of(context), textScaler: scaler)
              ..layout())
            .width;
        // A button with an icon: 16 before it, the icon, 8, the label, then 24.
        double width(String s) => 16 + 20 + 8 + label(s) + 24;
        // Measured with Read's longer label, so the two don't move when it changes.
        final fits = width(tr('Finding copies…')) + Gaps.min + width(tr('Add to library')) <= box.maxWidth;
        return fits
            ? Row(children: [Expanded(child: read), const SizedBox(width: Gaps.min), add])
            : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [read, const SizedBox(height: Gaps.min), add]);
      });
    });
    final chips = [
      for (final g in t.genres) (genreName(g), CatalogueQuery(sort: CatalogueSort.popular, genres: {g})),
      for (final x in t.tags) (x, CatalogueQuery(sort: CatalogueSort.popular, tags: {x})),
    ];
    final rows = app.settings.d('detail.tagRows').round();
    final others = [for (final n in t.names) if (n.title != catalogueName(t)) n];
    final top = desk ? 28.0 : 16.0;
    final people = t.authors.isNotEmpty || t.artists.isNotEmpty;
    final children = <Widget>[
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        head,
        if (people) ...[
          const SizedBox(height: 12),
          _Credits(authors: t.authors, artists: t.artists, browse: (a) => _browse(CatalogueQuery(sort: CatalogueSort.popular, authors: {a}))),
        ],
        const SizedBox(height: 16),
        buttons,
      ]),
      if (chips.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 16),
          child: FoldChips(rows: rows, groups: [
            ChipGroup(
              count: chips.length,
              width: (context, i) => SmallChip.widthOf(context, chips[i].$1),
              chip: (i) => SmallChip(chips[i].$1, onTap: () => _browse(chips[i].$2)),
            ),
          ]),
        ),
      if (t.description.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 16),
          child: FoldText(t.description, limit: app.settings.d('detail.aboutLength').round(), style: text.bodyMedium),
        ),
      if (others.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                icon: Icon(_namesOpen ? Icons.expand_less : Icons.expand_more, size: 18),
                label: Text(plural(others.length, '1 other name', '{n} other names')),
                onPressed: () => setState(() => _namesOpen = !_namesOpen),
              ),
            ),
            if (_namesOpen) SelectableText(others.map((n) => n.title).join('\n'), style: text.bodyMedium?.copyWith(color: p.muted)),
          ]),
        ),
      Padding(
        padding: const EdgeInsets.only(top: 16),
        child: Section(title: tr('Best version'), children: [_onSearch(_copies)]),
      ),
      _Similar(similar),
      const CatalogueCredit(),
    ];
    return Pane(
      title: catalogueName(t),
      onBack: () => Navigator.of(context).maybePop(),
      body: ListView(padding: withBarRoom(context, EdgeInsets.symmetric(horizontal: top, vertical: top)), children: [
        for (final c in children)
          Align(
            alignment: columnAlign(context),
            child: ConstrainedBox(constraints: const BoxConstraints.tightFor(width: 820), child: c),
          ),
      ]),
    );
  }

  static double _lineHeight(BuildContext context, TextStyle? style) =>
      (TextPainter(text: TextSpan(text: 'A', style: style), textDirection: TextDirection.ltr, textScaler: MediaQuery.textScalerOf(context))
            ..layout())
          .height;

  /// As many lines as fit in the height it's given; cut short, a tap shows it all, and another
  /// cuts it again.
  Widget _title(TextStyle? style) => LayoutBuilder(builder: (context, box) {
        final name = catalogueName(t);
        if (!box.maxHeight.isFinite) return SelectableText(name, style: style, onTap: () => setState(() => _titleOpen = false));
        final lines = math.max(2, box.maxHeight ~/ _lineHeight(context, style));
        final cut = (TextPainter(
                text: TextSpan(text: name, style: style),
                textDirection: Directionality.of(context),
                textScaler: MediaQuery.textScalerOf(context),
                maxLines: lines)
              ..layout(maxWidth: box.maxWidth))
            .didExceedMaxLines;
        final shown = Text(name, style: style, maxLines: lines, overflow: TextOverflow.ellipsis);
        return cut ? GestureDetector(onTap: () => setState(() => _titleOpen = true), child: shown) : shown;
      });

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
          line: SourceLine(g.source, versionLine(st)),
          trailing: i == 0 ? Padding(padding: const EdgeInsets.only(right: 8), child: Text(tr('Best'), style: RowText.help(context))) : null,
        ),
      for (final g in cmp.failed) CopyRow(gallery: g, line: SourceLine(g.source, tr('Couldn\'t compare'))),
      for (final g in cmp.waiting) CopyRow(gallery: g, line: Text(tr('Loading…'), style: RowText.help(context))),
      if (session.searching && session.left > 0) waiting(tr('Searching {n} sources…', {'n': session.left})),
    ]);
  }
}

/// MangaBaka's "Similar" for a title, one row of covers.
class _Similar extends StatelessWidget {
  const _Similar(this.similar);
  final Future<List<CatalogueTitle>> similar;
  @override
  Widget build(BuildContext context) => FutureBuilder<List<CatalogueTitle>>(
        future: similar,
        builder: (context, f) {
          final l = f.data ?? const [];
          if (l.isEmpty) return const SizedBox.shrink();
          const w = 120.0;
          final h = w / app.settings.d('grid.aspect') + captionHeight(context);
          final px = (w * MediaQuery.devicePixelRatioOf(context)).ceil();
          return Padding(
            padding: const EdgeInsets.only(top: 16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(tr('Similar'), style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
              ),
              SizedBox(
                height: h,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: l.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 10),
                  itemBuilder: (_, i) => SizedBox(width: w, child: RepaintBoundary(child: CatalogueTile(l[i], coverPx: px, layout: 'cover'))),
                ),
              ),
            ]),
          );
        },
      );
}

/// The catalogue narrowed by a genre, tag or person tapped on a title's page, with a way to keep
/// it as a tab.
class CatalogueQueryScreen extends StatelessWidget {
  const CatalogueQueryScreen(this.query, {super.key});
  final CatalogueQuery query;

  String get _name => [...query.genres.map(genreName), ...query.tags, ...query.authors].join(', ');

  @override
  Widget build(BuildContext context) => Pane(
        title: _name.isEmpty ? sortName(query.sort) : _name,
        onBack: () => Navigator.of(context).maybePop(),
        actions: [
          BarAction(Icons.add, tr('Keep as a tab'), () => addCatalogueTab(context, query: query, name: _name)),
        ],
        body: CatalogueGrid(query),
      );
}

/// Beside the cover: [rest] laid out first, then [title] in the height left beside the cover,
/// never less than [minTitle] (infinite: as tall as it needs).
class _BesideCover extends MultiChildRenderObjectWidget {
  _BesideCover({required this.cover, required this.minTitle, required Widget title, required Widget rest}) : super(children: [title, rest]);
  final double cover, minTitle;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderBesideCover(cover, minTitle);

  @override
  void updateRenderObject(BuildContext context, _RenderBesideCover r) => r
    ..cover = cover
    ..minTitle = minTitle;
}

class _BesideParent extends ContainerBoxParentData<RenderBox> {}

class _RenderBesideCover extends RenderBox
    with ContainerRenderObjectMixin<RenderBox, _BesideParent>, RenderBoxContainerDefaultsMixin<RenderBox, _BesideParent> {
  _RenderBesideCover(this._cover, this._minTitle);

  double _cover, _minTitle;
  set cover(double v) {
    if (v == _cover) return;
    _cover = v;
    markNeedsLayout();
  }

  set minTitle(double v) {
    if (v == _minTitle) return;
    _minTitle = v;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _BesideParent) child.parentData = _BesideParent();
  }

  @override
  void performLayout() {
    final title = firstChild!, rest = childAfter(title)!;
    final w = constraints.maxWidth;
    rest.layout(BoxConstraints(maxWidth: w), parentUsesSize: true);
    title.layout(BoxConstraints(maxWidth: w, maxHeight: math.max(_cover - rest.size.height, _minTitle)), parentUsesSize: true);
    (rest.parentData! as _BesideParent).offset = Offset(0, title.size.height);
    size = constraints.constrain(Size(w, title.size.height + rest.size.height));
  }

  @override
  void paint(PaintingContext context, Offset offset) => defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) => defaultHitTestChildren(result, position: position);
}

/// Who made it, a row per role: the role in a column as wide as the longest, the names wrapping
/// beside it. A row is one tap target; with more than one name it asks whose titles to show.
class _Credits extends StatelessWidget {
  const _Credits({required this.authors, required this.artists, required this.browse});
  final List<String> authors, artists;
  final void Function(String person) browse;

  /// A name that wraps only as a whole: non-breaking spaces, and a word joiner after a hyphen.
  static String _whole(String name) => name.replaceAll(' ', '\u00A0').replaceAll('-', '-\u2060');

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), style = Theme.of(context).textTheme.bodyMedium;
    final both = [for (final a in authors) if (artists.contains(a)) a];
    final rows = [
      if (both.isNotEmpty) (tr('Story & Art'), both),
      if (authors.where((a) => !both.contains(a)).toList() case final l when l.isNotEmpty) (tr('Story'), l),
      if (artists.where((a) => !both.contains(a)).toList() case final l when l.isNotEmpty) (tr('Art'), l),
    ];
    final scaler = MediaQuery.textScalerOf(context), dir = Directionality.of(context);
    final labelWidth = rows
        .map((r) => (TextPainter(text: TextSpan(text: r.$1, style: style), textDirection: dir, textScaler: scaler)..layout()).width)
        .fold(0.0, math.max);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final (role, names) in rows)
        Builder(
          builder: (context) => InkWell(
            borderRadius: BorderRadius.circular(Radii.sm),
            onTap: () => names.length == 1
                ? browse(names.single)
                : showActions(context, [
                    for (final a in names) MenuAct(tr('Titles by {name}', {'name': a}), () => browse(a), icon: Icons.person_outline),
                  ]),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Row(children: [
                SizedBox(width: labelWidth.ceilToDouble(), child: Text(role, style: style?.copyWith(color: p.muted))),
                const SizedBox(width: 16),
                Expanded(child: Text(names.map(_whole).join(', '), style: style?.copyWith(color: p.s.primary))),
              ]),
            ),
          ),
        ),
    ]);
  }
}
