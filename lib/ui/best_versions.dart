import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/settings.dart' show Settings, options, OptText;
import '../core/migrate.dart';
import '../core/l10n.dart';
import '../core/models.dart';
import '../core/versions.dart';
import '../core/compare_session.dart';
import '../core/search_session.dart';
import 'browse.dart' show sourceIcon;
import 'detail_screen.dart' show DetailScreen;
import 'kit/kit.dart';
import 'gallery_card.dart';
import 'tokens.dart';
import 'widgets.dart';

/// Moves the library's [from] to [to] (a series page with chapters) after asking. Undo in the toast.
Future<bool> moveTitle(BuildContext context, Gallery from, Gallery to) async {
  final site = app.sources[to.source]?.name ?? to.source;
  final saved = app.chapters.savedSeries(from.key) != null;
  final ok = await confirm(
      context,
      tr('Move to {site}?', {'site': site}),
      [tr('Progress, categories and reading settings go with it.'), if (saved) tr('Downloaded chapters stay in Downloads.')].join(' '),
      ok: tr('Move'));
  if (!ok) return false;
  final m = await migrate(from, to, history: app.history, shelf: app.shelf, settings: app.settings, filesKept: saved);
  if (context.mounted) toast(context, tr('Moved to {site}', {'site': site}), undo: m.undo);
  return true;
}

void openVersions(BuildContext context, Gallery g) {
  final page = context.widget is DetailScreen || context.findAncestorWidgetOfExactType<DetailScreen>() != null;
  Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => VersionsScreen(g, fromSeriesPage: page)));
}

/// The best copy of each title several sources have, above an all-sources search's rows. A
/// sliver whose rows are items of their own, each rebuilt only when [SearchSession] says its row
/// changed.
class BestVersions extends StatefulWidget {
  final SearchSession session;
  const BestVersions(this.session, {super.key});
  @override
  State<BestVersions> createState() => _BestVersionsState();
}

class _BestVersionsState extends State<BestVersions> {
  /// Each row's widget, kept while it stays where it is, so a change to which rows there are
  /// doesn't build the others again.
  final _items = <(String, bool, bool), Widget>{};

  SearchSession get session => widget.session;

  @override
  Widget build(BuildContext context) => Watch(
        on: [session.part(SearchSession.bestPart)],
        builder: (context, _) {
          final keys = session.bestRows;
          if (keys.isEmpty) return const SliverToBoxAdapter(child: SizedBox.shrink());
          final items = <(String, bool, bool), Widget>{
            for (final (i, k) in keys.indexed)
              (k, i == 0, i == keys.length - 1): _items[(k, i == 0, i == keys.length - 1)] ?? _item(k, i == 0, i == keys.length - 1),
          };
          _items
            ..clear()
            ..addAll(items);
          return SliverList.list(children: [_BestTitle(session), ...items.values]);
        },
      );

  Widget _item(String key, bool first, bool last) => Padding(
        key: ValueKey(key),
        padding: EdgeInsets.only(bottom: last ? 24 : 0),
        child: SectionRow(
          first: first,
          last: last,
          child: Watch(on: [session.part(SearchSession.rowPart(key)), app.settings.part('grid.')], builder: (context, _) {
            final r = session.row(key);
            return r == null ? const SizedBox.shrink() : BestCard(r, session);
          }),
        ),
      );
}

/// "Best versions", whether they may still change, and how the best is picked.
class _BestTitle extends StatelessWidget {
  final SearchSession session;
  const _BestTitle(this.session);

  @override
  Widget build(BuildContext context) => Watch(
        on: [session.part(SearchSession.statusPart), app.settings.part('versions.')],
        builder: (context, _) {
          final status = session.status, rank = options.firstWhere((o) => o.key == 'versions.rank');
          final by = app.settings.s('versions.rank');
          final p = Palette(context);
          return SectionTitle(
            tr('Best versions'),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              if (status != null)
                Tooltip(
                  message: switch (status) {
                    BestStatus.names => tr('Searching under its other names…'),
                    BestStatus.comparing => tr('Comparing sources…'),
                  },
                  child: const Padding(padding: EdgeInsets.all(8), child: Spinner(size: 14)),
                ),
              Builder(
                builder: (context) => TextButton(
                  style: TextButton.styleFrom(foregroundColor: p.muted, padding: const EdgeInsets.only(left: 12, right: 4)),
                  onPressed: () => showActions(context, [
                    MenuAct.header(tr('Best version')),
                    for (final MapEntry(key: k, value: name) in rank.choiceLabels.entries)
                      // Without page sizes there's nothing to order by them.
                      if (k != 'quality' || k == by || app.settings.b('versions.quality'))
                        MenuAct(name, () => app.settings.set('versions.rank', k), checked: k == by),
                  ]),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [Text(rank.choiceLabels[by] ?? by), const Icon(Icons.arrow_drop_down, size: 20)]),
                ),
              ),
            ]),
          );
        },
      );
}

/// One title: the best copy's cover, source and figures, and the other sources behind the line at
/// its foot. As tall from its first answer on, so nothing below it moves while sources come in.
class BestCard extends StatelessWidget {
  final BestRow row;
  final SearchSession session;
  const BestCard(this.row, this.session, {super.key});

  static const _cover = Size(92, 134), _pad = 12.0;

  /// How many of the others an opened row shows before "All".
  static const _some = 5;

  @override
  Widget build(BuildContext context) {
    final head = row.head, stats = row.stats, item = app.library.byKey[head.key], others = row.others;
    final closed = row.open == RowOpen.closed;
    void menu({Offset? at}) => showActions(context, _menu(context, head, row.whole), at: at);
    return FilteredRow(
      head,
      cover: GalleryCover(head, item: item, width: _cover.width),
      onTap: () => openDetail(context, head, item: item),
      builder: (context, cover, title, onTap) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        InkWell(
          onTap: onTap,
          onLongPress: () {
            haptic();
            menu();
          },
          onSecondaryTapUp: (d) => menu(at: d.globalPosition),
          child: Padding(
            padding: const EdgeInsets.only(left: _pad, top: _pad),
            child: KeepWords(
              top: true,
              need: math.max(widestWord(context, title, RowText.title(context)), SourceName.need(context, head.source)) + _pad,
              lead: Padding(
                padding: const EdgeInsets.only(right: _pad + 2, bottom: _pad),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(Radii.sm),
                  child: SizedBox.fromSize(size: _cover, child: cover),
                ),
              ),
              main: ConstrainedBox(
                constraints: BoxConstraints(minHeight: _cover.height + _pad),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                  Padding(
                    padding: const EdgeInsets.only(right: _pad),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: RowText.title(context)),
                      const SizedBox(height: 4),
                      SourceName(head.source, note: row.telling ? row.language.toUpperCase() : ''),
                      const SizedBox(height: 2),
                      row.compared == null
                          ? Text(tr('Comparing…'), style: RowText.help(context))
                          : stats == null
                              ? Text(tr('Couldn\'t compare'), style: RowText.help(context))
                              : CopyFigures(stats, px: !closed),
                    ]),
                  ),
                  if (others.isEmpty) const SizedBox(height: _pad) else _foot(context, others, closed),
                ]),
              ),
            ),
          ),
        ),
        if (!closed) ..._opened(context, others),
      ]),
    );
  }

  Widget _foot(BuildContext context, List<OtherCopy> others, bool closed) {
    final p = Palette(context);
    final label = row.waiting
        ? tr('{n} of {m} sources in', {'n': row.sourcesIn, 'm': row.copies.length})
        : plural(others.length, '1 other source', '{n} other sources');
    return InkWell(
      onTap: () => session.show(row.key, closed ? RowOpen.some : RowOpen.closed),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.only(right: _pad),
          child: KeepWords(
            need: widestWord(context, label, RowText.help(context)),
            lead: Padding(padding: const EdgeInsetsDirectional.only(end: 8), child: _SourceStack([for (final o in others.take(3)) o])),
            main: Text(label, style: RowText.help(context)),
            side: Icon(closed ? Icons.expand_more : Icons.expand_less, color: p.muted),
          ),
        ),
      ),
    );
  }

  List<Widget> _opened(BuildContext context, List<OtherCopy> others) {
    // One more than fit is shown instead of a button for it alone.
    final shown = row.open == RowOpen.all || others.length <= _some + 1 ? others : others.take(_some).toList();
    final columns = CopyColumns.of(context, shown);
    return [
      for (final o in shown) CopyLine(o, columns, menu: o.waiting ? null : () => _menu(context, o.gallery, row.whole)),
      if (shown.length < others.length)
        InkWell(
          onTap: () => session.show(row.key, RowOpen.all),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: _pad + 4, vertical: 8),
              child: Row(children: [
                Expanded(
                    child: Text(tr('All {n} sources', {'n': others.length}),
                        style: Theme.of(context).textTheme.labelLarge?.copyWith(color: Theme.of(context).colorScheme.primary))),
                Icon(Icons.expand_more, color: Theme.of(context).colorScheme.primary),
              ]),
            ),
          ),
        ),
      const SizedBox(height: 8),
    ];
  }
}

/// A few sources' icons, one over the next, faint while their copy is on its way.
class _SourceStack extends StatelessWidget {
  final List<OtherCopy> copies;
  const _SourceStack(this.copies);

  static const _icon = 18.0, _step = 15.0, _edge = 2.0;

  @override
  Widget build(BuildContext context) {
    final p = Palette(context);
    return ExcludeSemantics(
      child: SizedBox(
        width: _step * (copies.length - 1) + _icon + 2 * _edge,
        height: _icon + 2 * _edge,
        child: Stack(children: [
          for (final (i, o) in copies.indexed)
            if (app.sources[o.gallery.source] case final src?)
              PositionedDirectional(
                start: _step * i,
                child: DecoratedBox(
                  decoration: BoxDecoration(color: p.card, borderRadius: BorderRadius.circular(Radii.sm)),
                  child: Padding(
                      padding: const EdgeInsets.all(_edge), child: Opacity(opacity: o.waiting ? 0.35 : 1, child: sourceIcon(src, size: _icon))),
                ),
              ),
        ]),
      ),
    );
  }
}

/// How wide the columns of a list of [CopyLine]s are, so they line up; [name] is the least the
/// sources' names need.
class CopyColumns {
  final double name, px, count;
  const CopyColumns._(this.name, this.px, this.count);

  static TextStyle? _nameStyle(BuildContext c) => Theme.of(c).textTheme.bodyMedium;

  static String _px(VersionStats s) => s.px > 0 ? '${s.px} px' : '';
  static String _count(VersionStats s) => '${s.chapters > 0 ? s.chapters : s.pages}';
  static TextStyle? _countStyle(BuildContext c) => Theme.of(c).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600);

  factory CopyColumns.of(BuildContext context, List<OtherCopy> copies) {
    final all = [for (final c in copies) ?c.stats];
    double widest(Iterable<String> texts, TextStyle? style) =>
        texts.toSet().fold(0.0, (w, t) => t.isEmpty ? w : math.max(w, measureText(context, t, style).width.ceilToDouble()));
    final help = RowText.help(context);
    return CopyColumns._(
        copies.fold(0.0, (w, c) => math.max(w, widestWord(context, app.sources[c.gallery.source]?.name ?? c.gallery.source, _nameStyle(context)))),
        widest(all.map(_px), help),
        math.max(widest(all.map(_count), _countStyle(context)), widest(all.map((s) => updatedAgo(s) ?? ''), help)));
  }
}

/// One of a title's copies in a few columns: its source, how wide its pages are, and its chapters
/// over when it was updated.
class CopyLine extends StatelessWidget {
  final OtherCopy copy;
  final CopyColumns columns;
  final List<MenuAct> Function()? menu;
  const CopyLine(this.copy, this.columns, {super.key, this.menu});

  @override
  Widget build(BuildContext context) {
    final g = copy.gallery, s = copy.stats, src = app.sources[g.source], help = RowText.help(context);
    final name = src?.name ?? g.source, style = CopyColumns._nameStyle(context);
    final warn = help?.copyWith(color: StatusColors.warn(context));
    return InkWell(
      onTap: () => openDetail(context, g, item: app.library.byKey[g.key]),
      onLongPress: menu == null
          ? null
          : () {
              haptic();
              showActions(context, menu!());
            },
      onSecondaryTapUp: menu == null ? null : (d) => showActions(context, menu!(), at: d.globalPosition),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          child: KeepWords(
            need: columns.name,
            lead: src == null ? null : Padding(padding: const EdgeInsetsDirectional.only(end: 12), child: sourceIcon(src, size: 24)),
            main: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text(name, style: style),
              if (copy.waiting) Text(tr('Loading…'), style: help) else if (s == null) Text(tr('Couldn\'t compare'), style: help),
              if (s != null)
                for (final w in _warnings(s)) Text(w, style: warn),
            ]),
            side: s == null
                ? null
                : Row(mainAxisSize: MainAxisSize.min, children: [
                    if (columns.px > 0)
                      Padding(
                          padding: const EdgeInsetsDirectional.only(start: 12),
                          child: SizedBox(width: columns.px, child: Text(CopyColumns._px(s), textAlign: TextAlign.end, style: help))),
                    const SizedBox(width: 16),
                    SizedBox(
                      width: columns.count,
                      child: Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
                        Text(CopyColumns._count(s),
                            semanticsLabel: s.chapters > 0 ? plural(s.chapters, '1 chapter', '{n} chapters') : plural(s.pages, '1 page', '{n} pages'),
                            style: CopyColumns._countStyle(context)),
                        if (updatedAgo(s) case final ago?) Text(ago, style: help),
                      ]),
                    ),
                  ]),
          ),
        ),
      ),
    );
  }
}

List<MenuAct> _menu(BuildContext context, Gallery g, VersionGroup gr) => [
      MenuAct(tr('Open'), () => openDetail(context, g, item: app.library.byKey[g.key]), icon: Icons.open_in_new),
      MenuAct(tr('Not the same title'), () => keepApart(context, g, gr), icon: Icons.call_split),
    ];

void keepApart(BuildContext context, Gallery g, VersionGroup gr) {
  final before = app.settings.versionsApart;
  app.settings.versionsApart = {...before, for (final c in gr.copies) if (c.key != g.key) apartKey(c, g)};
  toast(context, tr('Kept apart from the others'), undo: () => app.settings.versionsApart = before);
}

class _Waiting extends StatelessWidget {
  final String text;
  const _Waiting(this.text);
  @override
  Widget build(BuildContext context) => Row(children: [
        const Spinner(size: 14),
        const SizedBox(width: 8),
        Flexible(child: Text(text, style: RowText.help(context))),
      ]);
}

/// Every copy of one library title, best first, each one a tap from becoming the library's.
class VersionsScreen extends StatefulWidget {
  final Gallery gallery;

  /// Opened from [gallery]'s series page, which a move then replaces.
  final bool fromSeriesPage;
  const VersionsScreen(this.gallery, {super.key, this.fromSeriesPage = false});
  @override
  State<VersionsScreen> createState() => _VersionsScreenState();
}

class _VersionsScreenState extends State<VersionsScreen> {
  late final session = CompareSession(widget.gallery,
      copies: app.copies, away: app.persist, batch: app.persist ? const Duration(milliseconds: 100) : Duration.zero)
    ..start();

  @override
  void dispose() {
    session.dispose();
    super.dispose();
  }

  Future<void> _move(Gallery from, Gallery to) async {
    if (!await moveTitle(context, from, to) || !mounted) return;
    final nav = Navigator.of(context)..pop();
    if (widget.fromSeriesPage) nav.pushReplacement(MaterialPageRoute<void>(builder: (_) => DetailScreen(to, item: app.library.byKey[to.key])));
  }

  @override
  Widget build(BuildContext context) => Watch(
      on: [session, for (final k in const ['versions.', Settings.chapterPart, 'grid.titleLang', 'browse.languages', 'ui.layout']) app.settings.part(k)],
      builder: (context, _) => _build(context));

  Widget _build(BuildContext context) {
    final gr = session.group, cmp = session.compared, current = session.current;
    final Widget body;
    final searchingRow = _Waiting(tr('Searching {n} sources…', {'n': session.left}));
    if (!session.started || (gr == null && session.searching)) {
      body = searchingRow;
    } else if (gr == null) {
      body = EmptyState(Icons.search_off, tr('No other source has it'));
    } else if (cmp == null) {
      body = _Waiting(tr('Comparing {n} sources…', {'n': gr.copies.length}));
    } else {
      body = Section(children: [
        for (final (g, st) in cmp.ranked)
          CopyRow(
            gallery: g,
            line: CopyInfo(g.source, st),
            menu: g.key == current.key ? null : () => _menu(context, g, gr),
            trailing: g.key == current.key
                ? Padding(padding: const EdgeInsets.only(right: 8), child: Text(tr('Current'), style: RowText.help(context)))
                : TextButton(onPressed: () => _move(current, g), child: Text(tr('Move here'))),
          ),
        for (final g in cmp.failed) CopyRow(gallery: g, line: SourceName(g.source, note: tr('Couldn\'t compare'))),
        for (final g in cmp.waiting) CopyRow(gallery: g, line: _Waiting(tr('Loading…'))),
        if (session.searching && session.left > 0)
          ConstrainedBox(constraints: const BoxConstraints(minHeight: 48), child: Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8), child: searchingRow)),
      ]);
    }
    final desk = isDesktop(context);
    return Pane(
      title: tr('Compare sources'),
      subtitle: displayTitle(widget.gallery),
      onBack: () => Navigator.of(context).maybePop(),
      body: body is EmptyState
          ? body
          : ListView(padding: withBarRoom(context, EdgeInsets.all(desk ? 28 : 16)), children: [
              Align(alignment: columnAlign(context), child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 820), child: body)),
            ]),
    );
  }
}

/// Library titles checked one by one for a better copy elsewhere.
class BetterSourcesScreen extends StatefulWidget {
  final List<Gallery> titles;
  const BetterSourcesScreen(this.titles, {super.key});
  @override
  State<BetterSourcesScreen> createState() => _BetterSourcesScreenState();
}

class _BetterSourcesScreenState extends State<BetterSourcesScreen> {
  late final BetterSources session;

  /// Built once: each row watches its own title, so a title checked redraws its row alone.
  late final List<Widget> rows = [
    for (final g in widget.titles)
      Watch(key: ValueKey(g.key), on: [session.part(BetterSources.titlePart(g.key))], builder: (context, _) => _row(context, g)),
  ];

  @override
  void initState() {
    super.initState();
    session = BetterSources(widget.titles, copies: app.copies, away: app.persist, batch: app.persist ? const Duration(milliseconds: 100) : Duration.zero);
    unawaited(session.start());
  }

  @override
  void dispose() {
    session.dispose();
    super.dispose();
  }

  Future<void> _move(String key, Better f) async {
    if (!await moveTitle(context, f.current, f.best.$1) || !mounted) return;
    session.moved(key);
  }

  Widget _row(BuildContext context, Gallery g) {
    final f = session.better(g.key);
    return switch (session.state(g.key)) {
      BetterState.waiting => CopyRow(gallery: g, line: Text(tr('Waiting'), style: RowText.help(context))),
      BetterState.searching => CopyRow(gallery: g, line: _Waiting(tr('Searching…'))),
      BetterState.comparing => CopyRow(gallery: g, line: _Waiting(tr('Comparing sources…'))),
      BetterState.alone => CopyRow(gallery: g, line: Text(tr('No other source has it'), style: RowText.help(context))),
      BetterState.best => CopyRow(gallery: g, line: Text(tr('Already the best copy'), style: RowText.help(context)), onTap: () => openVersions(context, g)),
      BetterState.moved => CopyRow(gallery: f!.best.$1, line: SourceName(f.best.$1.source, note: tr('Moved here'))),
      BetterState.better => CopyRow(
          gallery: g,
          onTap: () => openVersions(context, g),
          line: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            CopyInfo(f!.best.$1.source, f.best.$2),
            const SizedBox(height: 8),
            CopyInfo(g.source, f.mine, note: tr('in your library')),
          ]),
          trailing: TextButton(onPressed: () => _move(g.key, f), child: Text(tr('Move'))),
        ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final desk = isDesktop(context);
    return Watch(
      on: [session.part(BetterSources.checkedPart), app.settings.part('ui.layout')],
      builder: (context, _) => Pane(
        title: tr('Better sources'),
        subtitle: tr('{done} of {n} checked', {'done': session.checked, 'n': widget.titles.length}),
        onBack: () => Navigator.of(context).maybePop(),
        body: ListView(padding: withBarRoom(context, EdgeInsets.all(desk ? 28 : 16)), children: [
          Align(alignment: columnAlign(context), child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 820), child: Section(children: rows))),
        ]),
      ),
    );
  }
}

/// When a copy got its newest chapter ("2 days ago"); null when the site doesn't say.
String? updatedAgo(VersionStats s) {
  final now = DateTime.now(), u = s.updated;
  return u == null ? null : timeAgo(u.isAfter(now) ? now : u);
}

/// What's wrong with a copy, if anything.
List<String> _warnings(VersionStats s) => [
      if (s.missing > 0) plural(s.missing, '1 missing', '{n} missing'),
      if (s.broken) tr('pages didn\'t load') else if (s.slow) tr('slow'),
    ];

/// A copy in one line: "142 chapters · 3 missing · 1600 px · 2 days ago". [px]: how wide its pages
/// are, too.
class CopyFigures extends StatelessWidget {
  final VersionStats stats;
  final bool px;
  const CopyFigures(this.stats, {super.key, this.px = true});

  @override
  Widget build(BuildContext context) {
    final s = stats, help = RowText.help(context);
    final parts = [
      if (s.chapters > 0 || s.pages > 0)
        (
          s.chapters > 0 ? plural(s.chapters, '1 chapter', '{n} chapters') : plural(s.pages, '1 page', '{n} pages'),
          TextStyle(fontWeight: FontWeight.w600, color: Theme.of(context).colorScheme.onSurface),
        ),
      for (final w in _warnings(s)) (w, TextStyle(color: StatusColors.warn(context))),
      if (px && s.px > 0) ('${s.px} px', null),
      if (updatedAgo(s) case final ago?) (ago, null),
    ];
    // A line ends between two figures, inside one only when it's wider than the line.
    return MergeSemantics(
      child: Wrap(children: [
        for (final (i, (text, style)) in parts.indexed)
          Text.rich(TextSpan(children: [TextSpan(text: text, style: style), if (i < parts.length - 1) const TextSpan(text: ' · ')]), style: help),
      ]),
    );
  }
}

/// A source's icon and name, and a [note] after it ("EN").
class SourceName extends StatelessWidget {
  final String source, note;
  const SourceName(this.source, {super.key, this.note = ''});

  /// The width a line of [source]'s takes without breaking the source's name.
  static double need(BuildContext context, String source) {
    final src = app.sources[source];
    return (src == null ? 0 : 16 + 6) + widestWord(context, src?.name ?? source, RowText.help(context));
  }

  @override
  Widget build(BuildContext context) {
    final src = app.sources[source], name = src?.name ?? source;
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (src != null) Padding(padding: const EdgeInsetsDirectional.only(top: 1, end: 6), child: sourceIcon(src, size: 16)),
      Flexible(child: Text(note.isEmpty ? name : '$name · $note', style: RowText.help(context))),
    ]);
  }
}

/// A copy's source, with its language, over its figures.
class CopyInfo extends StatelessWidget {
  final String source, note;
  final VersionStats stats;
  const CopyInfo(this.source, this.stats, {super.key, this.note = ''});

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        SourceName(source, note: [if (stats.language.isNotEmpty) stats.language.toUpperCase(), if (note.isNotEmpty) note].join(' · ')),
        const SizedBox(height: 2),
        CopyFigures(stats),
      ]);
}

/// A copy: its cover, title and [line], opening its page on tap.
class CopyRow extends StatelessWidget {
  final Gallery gallery;
  final Widget line;
  final Widget? trailing;
  final List<MenuAct> Function()? menu;
  final VoidCallback? onTap;
  const CopyRow({super.key, required this.gallery, required this.line, this.trailing, this.menu, this.onTap});

  @override
  Widget build(BuildContext context) {
    const coverW = 44.0;
    final item = app.library.byKey[gallery.key];
    return FilteredRow(
      gallery,
      key: ValueKey(gallery.key),
      cover: GalleryCover(gallery, item: item, width: coverW),
      onTap: onTap ?? () => openDetail(context, gallery, item: item),
      builder: (context, cover, title, onTap) => InkWell(
        onTap: onTap,
        onLongPress: menu == null
            ? null
            : () {
                haptic();
                showActions(context, menu!());
              },
        onSecondaryTapUp: menu == null ? null : (d) => showActions(context, menu!(), at: d.globalPosition),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: EdgeInsets.fromLTRB(12, 8, trailing == null ? 12 : 4, 8),
            child: Row(children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(Radii.sm),
                child: SizedBox(width: coverW, height: coverW * 1.45, child: cover),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: KeepWords(
                  need: math.max(widestWord(context, title, RowText.title(context)), SourceName.need(context, gallery.source)),
                  main: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: RowText.title(context)),
                    const SizedBox(height: 3),
                    line,
                  ]),
                  side: trailing,
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}
