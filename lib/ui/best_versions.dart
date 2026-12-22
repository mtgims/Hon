import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/settings.dart' show Settings;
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
        on: [session.part(SearchSession.bestPart), session.part(SearchSession.statusPart)],
        builder: (context, _) {
          final keys = session.bestRows, status = session.status;
          if (keys.isEmpty) return const SliverToBoxAdapter(child: SizedBox.shrink());
          final n = keys.length + (status == null ? 0 : 1);
          final items = <(String, bool, bool), Widget>{
            for (final (i, k) in keys.indexed) (k, i == 0, i == n - 1): _items[(k, i == 0, i == n - 1)] ?? _item(k, i == 0, i == n - 1),
          };
          _items
            ..clear()
            ..addAll(items);
          return SliverList.list(children: [
            SectionTitle(tr('Best versions')),
            ...items.values,
            if (status != null)
              Padding(
                key: const ValueKey(#status),
                padding: const EdgeInsets.only(bottom: 24),
                child: SectionRow(
                  first: false,
                  last: true,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 48),
                    child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        child: _Waiting(switch (status) {
                          BestStatus.names => tr('Searching under its other names…'),
                          BestStatus.comparing => tr('Comparing sources…'),
                        })),
                  ),
                ),
              ),
          ]);
        },
      );

  Widget _item(String key, bool first, bool last) => Padding(
        key: ValueKey(key),
        padding: EdgeInsets.only(bottom: last ? 24 : 0),
        child: SectionRow(
          first: first,
          last: last,
          child: Watch(on: [session.part(SearchSession.rowPart(key)), Motion.part], builder: (context, _) {
            final r = session.row(key);
            return r == null ? const SizedBox.shrink() : _row(context, r);
          }),
        ),
      );

  Widget _row(BuildContext context, BestRow row) {
    // The row is there from the first answer; what's known fills it in, so nothing below moves.
    final cmp = row.compared;
    final best = cmp?.ranked.firstOrNull;
    final head = best?.$1 ?? row.copies.first;
    final List<(Gallery, Widget)> others = cmp == null
        ? [for (final g in row.copies.skip(1)) (g, _Waiting(tr('Loading…')))]
        : [
            for (final r in cmp.ranked.skip(1)) (r.$1, SourceLine(r.$1.source, versionLine(r.$2))),
            for (final g in cmp.failed) (g, SourceLine(g.source, tr('Couldn\'t compare'))),
            for (final g in cmp.waiting) (g, _Waiting(tr('Loading…'))),
          ];
    final waiting = cmp?.waiting.length ?? row.copies.length;
    final Widget summary = cmp == null
        ? Text(tr('Comparing…'), key: const ValueKey(''), style: RowText.help(context))
        : SourceLine(head.source, best == null ? tr('Couldn\'t compare') : versionLine(best.$2), key: ValueKey('${head.key} ${best?.$2.chapters}'));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      CopyRow(
        gallery: head,
        line: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          AnimatedSwitcher(
            duration: Motion.of(Motion.medium),
            layoutBuilder: (current, previous) => Stack(alignment: Alignment.topLeft, children: [...previous, ?current]),
            child: summary,
          ),
          const SizedBox(height: 4),
          SourceStrip(row.copies, loaded: (g) => row.loaded.contains(g.key), best: best?.$1.key),
        ]),
        menu: () => _menu(context, head, row.whole),
        trailing: others.isEmpty
            ? null
            : Tooltip(
                message: [
                  plural(others.length, '1 other source', '{n} other sources'),
                  if (waiting > 0) plural(waiting, '1 still loading', '{n} still loading'),
                ].join(' · '),
                child: TextButton.icon(
                  onPressed: () => session.toggle(row.key),
                  icon: waiting > 0 ? const Spinner(size: 14) : Icon(row.open ? Icons.expand_less : Icons.expand_more),
                  label: Text('+${others.length}'),
                ),
              ),
      ),
      if (row.open)
        for (final (g, line) in others)
          CopyRow(gallery: g, cover: false, line: line, menu: cmp == null || cmp.waiting.contains(g) ? null : () => _menu(context, g, row.whole)),
    ]);
  }
}

/// One small icon per copy's source, in search order: faint while it loads, solid once it's in,
/// ringed for the best. As many as fit, then "+n".
class SourceStrip extends StatelessWidget {
  final List<Gallery> copies;
  final bool Function(Gallery) loaded;
  final String? best;
  const SourceStrip(this.copies, {super.key, required this.loaded, this.best});

  static const _icon = 16.0, _slot = 22.0;

  @override
  Widget build(BuildContext context) {
    final p = Theme.of(context).colorScheme;
    final done = copies.where(loaded).length;
    return Semantics(
      label: tr('Sources in: {n} of {m}', {'n': done, 'm': copies.length}),
      excludeSemantics: true,
      child: SizedBox(
        height: _slot,
        child: LayoutBuilder(builder: (context, c) {
          final fit = math.max(1, (c.maxWidth / _slot).floor());
          final shown = copies.length <= fit ? copies : copies.take(fit - 1).toList();
          return Row(children: [
            for (final g in shown)
              if (app.sources[g.source] case final src?)
                SizedBox.square(
                  dimension: _slot,
                  child: Center(
                    child: AnimatedOpacity(
                      opacity: loaded(g) ? 1 : 0.3,
                      duration: Motion.of(Motion.medium),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(Radii.sm),
                          border: Border.all(color: g.key == best ? p.primary : Colors.transparent, width: 1.5),
                        ),
                        child: Padding(padding: const EdgeInsets.all(1.5), child: sourceIcon(src, size: _icon)),
                      ),
                    ),
                  ),
                ),
            if (shown.length < copies.length) Text('+${copies.length - shown.length}', style: RowText.help(context)),
          ]);
        }),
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
            line: SourceLine(g.source, versionLine(st)),
            menu: g.key == current.key ? null : () => _menu(context, g, gr),
            trailing: g.key == current.key
                ? Padding(padding: const EdgeInsets.only(right: 8), child: Text(tr('Current'), style: RowText.help(context)))
                : TextButton(onPressed: () => _move(current, g), child: Text(tr('Move here'))),
          ),
        for (final g in cmp.failed) CopyRow(gallery: g, line: SourceLine(g.source, tr('Couldn\'t compare'))),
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
      BetterState.moved => CopyRow(gallery: f!.best.$1, line: SourceLine(f.best.$1.source, tr('Moved here'))),
      BetterState.better => CopyRow(
          gallery: g,
          onTap: () => openVersions(context, g),
          line: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SourceLine(f!.best.$1.source, versionLine(f.best.$2)),
            const SizedBox(height: 2),
            SourceLine(g.source, '${tr('in your library')} · ${versionLine(f.mine)}'),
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

/// "142 chapters · up to 145 · no gaps · EN · 1600 px · updated 2 days ago".
String versionLine(VersionStats s) {
  String num(double n) => n == n.roundToDouble() ? '${n.round()}' : '$n';
  final now = DateTime.now();
  return [
    if (s.chapters > 0) plural(s.chapters, '1 chapter', '{n} chapters') else if (s.pages > 0) plural(s.pages, '1 page', '{n} pages'),
    if (s.last case final l? when l.floor() > s.chapters) tr('up to {n}', {'n': num(l)}),
    if (s.chapters > 1 && s.last != null) s.missing == 0 ? tr('no gaps') : plural(s.missing, '1 missing', '{n} missing'),
    if (s.language.isNotEmpty) s.language.toUpperCase(),
    if (s.px > 0) '${s.px} px',
    if (s.broken) tr('pages didn\'t load'),
    if (s.slow) tr('slow'),
    if (s.updated case final u?) tr('updated {when}', {'when': timeAgo(u.isAfter(now) ? now : u)}),
  ].join(' · ');
}

class SourceLine extends StatelessWidget {
  final String source, text;
  const SourceLine(this.source, this.text, {super.key});

  /// The width a line of [source]'s takes without breaking the source's name.
  static double need(BuildContext context, String source) {
    final src = app.sources[source];
    return (src == null ? 0 : 16 + 6) + widestWord(context, src?.name ?? source, RowText.help(context)?.copyWith(fontWeight: FontWeight.w600));
  }

  @override
  Widget build(BuildContext context) {
    final src = app.sources[source];
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (src != null) Padding(padding: const EdgeInsets.only(top: 1, right: 6), child: sourceIcon(src, size: 16)),
      Flexible(
        child: Text.rich(
          TextSpan(children: [
            TextSpan(text: src?.name ?? source, style: const TextStyle(fontWeight: FontWeight.w600)),
            if (text.isNotEmpty) TextSpan(text: ' · $text'),
          ]),
          style: RowText.help(context),
        ),
      ),
    ]);
  }
}

/// A copy: its cover, title and [line], opening its page on tap.
class CopyRow extends StatelessWidget {
  final Gallery gallery;
  final bool cover;
  final Widget line;
  final Widget? trailing;
  final List<MenuAct> Function()? menu;
  final VoidCallback? onTap;
  const CopyRow({super.key, required this.gallery, this.cover = true, required this.line, this.trailing, this.menu, this.onTap});

  @override
  Widget build(BuildContext context) => Watch(on: [app.settings.part('grid.')], builder: (context, _) => _build(context));

  Widget _build(BuildContext context) {
    const coverW = 44.0;
    final item = app.library.byKey[gallery.key];
    return InkWell(
      onTap: onTap ?? () => openDetail(context, gallery, item: item),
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
          padding: EdgeInsets.fromLTRB(cover ? 12 : 12 + coverW + 12, 8, trailing == null ? 12 : 4, 8),
          child: Row(children: [
            if (cover) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(Radii.sm),
                child: SizedBox(width: coverW, height: coverW * 1.45, child: GalleryCover(gallery, item: item, width: coverW)),
              ),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: KeepWords(
                need: math.max(cover ? widestWord(context, displayTitle(gallery), RowText.title(context)) : 0, SourceLine.need(context, gallery.source)),
                main: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  if (cover) ...[
                    Text(displayTitle(gallery), maxLines: 2, overflow: TextOverflow.ellipsis, style: RowText.title(context)),
                    const SizedBox(height: 3),
                  ],
                  line,
                ]),
                side: trailing,
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
