import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/settings.dart' show Settings;
import '../core/migrate.dart';
import '../core/l10n.dart';
import '../core/models.dart';
import '../core/versions.dart';
import '../core/copies.dart';
import '../core/work.dart';
import 'browse.dart' show sourceIcon;
import 'detail_screen.dart' show DetailScreen;
import 'kit/kit.dart';
import 'gallery_card.dart';
import 'tokens.dart';
import 'widgets.dart';
import '../core/telemetry.dart';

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

/// The best copy of each title several sources have, above an all-sources search's rows.
class BestVersions extends StatefulWidget {
  /// Source id → its shown results, in order; sources still searching are absent.
  final Map<String, List<Gallery>> results;

  /// What was searched, whose title is looked for under its other names on the sources that
  /// answered without it, and whether every source has answered.
  final String query;
  final bool done;
  const BestVersions(this.results, {super.key, this.query = '', this.done = false});
  @override
  State<BestVersions> createState() => _BestVersionsState();
}

class _BestVersionsState extends State<BestVersions> with AutomaticKeepAliveClientMixin, RebuildWhenShown {
  // In a lazy list: scrolled away, it would forget the series pages it loaded.
  @override
  bool get wantKeepAlive => true;

  final loader = CopyLoader(app.copies);
  final open = <String>{};

  @override
  void initState() {
    super.initState();
    loader.addListener(_update);
  }

  void _update() => whenShown(() {});

  late var _other = _otherNames();

  OtherNames _otherNames() => OtherNames(app.copies, loader, widget.query, changed: () {
        if (mounted) whenShown(() {});
      });

  @override
  void didUpdateWidget(BestVersions old) {
    super.didUpdateWidget(old);
    if (old.query != widget.query) {
      _other.stop();
      _other = _otherNames();
    }
  }

  /// The last grouping, kept while the same copies come back: this rebuilds on every answer.
  ({Map<String, List<Gallery>> results, Set<String> apart, List<VersionGroup> groups})? _last;

  List<VersionGroup> _groups(Map<String, List<Gallery>> results, Set<String> apart) {
    final l = _last;
    bool same(List<Gallery>? a, List<Gallery> b) => a != null && a.length == b.length && [for (var i = 0; i < b.length; i++) identical(a[i], b[i])].every((x) => x);
    if (l != null && l.apart.length == apart.length && l.apart.containsAll(apart) && l.results.length == results.length && results.entries.every((e) => same(l.results[e.key], e.value))) {
      return l.groups;
    }
    // Many sources answer within seconds and grouping is slow with many: once it's slow, it
    // waits ten times as long as it took, the last answers included.
    final wait = _took < const Duration(milliseconds: 8) ? Duration.zero : _took * 10;
    final since = DateTime.now().difference(_grouped);
    if (l != null && since < wait) {
      _later ??= Timer(wait - since, () {
        _later = null;
        if (mounted) whenShown(() {});
      });
      return l.groups;
    }
    final w = Stopwatch()..start();
    final groups = Telemetry.time('group', () => groupVersions(results, apart: apart), () => {'sources': results.length, 'copies': results.values.fold<int>(0, (a, l) => a + l.length)});
    _took = w.elapsed;
    _grouped = DateTime.now();
    _last = (results: results, apart: {...apart}, groups: groups);
    return groups;
  }

  DateTime _grouped = DateTime(0);
  Duration _took = Duration.zero;
  Timer? _later;

  @override
  void dispose() {
    _later?.cancel();
    _other.stop();
    loader.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final s = app.settings, depth = s.d('versions.depth').round();
    var ready = true;
    final results = <String, List<Gallery>>{};
    for (final MapEntry(:key, :value) in widget.results.entries) {
      final r = loader.withSeriesPages(value, depth);
      results[key] = r.items;
      ready = ready && r.ready;
    }
    _other.offer(results);
    for (final MapEntry(:key, :value) in _other.found.entries) {
      final base = results[key] ?? const <Gallery>[];
      results[key] = [...base, for (final g in value) if (!base.any((b) => b.key == g.key)) g];
    }
    final groups = _groups(results, s.versionsApart).take(s.d('versions.count').round()).toList();
    for (final gr in groups) {
      loader.load(gr);
    }
    final mine = app.copies.myLanguages(chapters: true).toList();
    final rows = [
      for (final gr in groups)
        for (final row in s.b('versions.byLanguage') ? languageRows(gr, loader.languagesOf, mine: mine, query: widget.query) : [LanguageRow('', gr)]) (row, gr),
    ];
    if (rows.isEmpty) return const SizedBox.shrink();
    // One row for as long as anything may still change the groups: shown and hidden by each
    // answer and series page, it blinked at the bottom.
    final busy = _other.busy ? tr('Searching under its other names…') : (!widget.done || !ready ? tr('Comparing sources…') : null);
    return Section(
      title: tr('Best versions'),
      children: [
        for (final (row, gr) in rows) _group(context, row, gr),
        if (busy != null)
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8), child: _Waiting(busy))),
      ],
    );
  }

  /// [row]: one language's copies of the title [whole].
  Widget _group(BuildContext context, LanguageRow row, VersionGroup whole) {
    final gr = row.group;
    // The row is there from the first answer; what's known fills it in, so nothing below moves.
    final cmp = loader.compare(gr, partial: true, language: row.language);
    final best = cmp?.ranked.firstOrNull;
    final head = best?.$1 ?? gr.copies.first;
    final List<(Gallery, Widget)> others = cmp == null
        ? [for (final g in gr.copies.skip(1)) (g, _Waiting(tr('Loading…')))]
        : [
            for (final r in cmp.ranked.skip(1)) (r.$1, SourceLine(r.$1.source, versionLine(r.$2))),
            for (final g in cmp.failed) (g, SourceLine(g.source, tr('Couldn\'t compare'))),
            for (final g in cmp.waiting) (g, _Waiting(tr('Loading…'))),
          ];
    final waiting = cmp?.waiting.length ?? gr.copies.length;
    final expanded = open.contains(row.key);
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
          SourceStrip(gr.copies, loaded: (g) => loader.copy(g, language: row.language)?.$2 != null, best: best?.$1.key),
        ]),
        menu: () => _menu(context, head, whole),
        trailing: others.isEmpty
            ? null
            : Tooltip(
                message: [
                  plural(others.length, '1 other source', '{n} other sources'),
                  if (waiting > 0) plural(waiting, '1 still loading', '{n} still loading'),
                ].join(' · '),
                child: TextButton.icon(
                  onPressed: () => setState(() => expanded ? open.remove(row.key) : open.add(row.key)),
                  icon: waiting > 0 ? const Spinner(size: 14) : Icon(expanded ? Icons.expand_less : Icons.expand_more),
                  label: Text('+${others.length}'),
                ),
              ),
      ),
      if (expanded)
        for (final (g, line) in others)
          CopyRow(gallery: g, cover: false, line: line, menu: cmp == null || cmp.waiting.contains(g) ? null : () => _menu(context, g, whole)),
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
  final loader = CopyLoader(app.copies);
  final _stop = Stop();
  Map<String, List<Gallery>>? results;
  bool searching = true;
  late final Gallery current = widget.gallery;

  @override
  void initState() {
    super.initState();
    loader.addListener(() => setState(() {}));
    loader.fetch(current, fresh: true).then((d) {
      if (mounted) setState(() => results = {});
      return app.copies.searchOthers(d ?? current, loader, stop: _stop, each: (id, l) {
        if (mounted) setState(() => results = {...?results, id: l});
      });
    }).then((r) {
      if (mounted) setState(() => searching = false);
    });
  }

  @override
  void dispose() {
    _stop.stop();
    loader.dispose();
    super.dispose();
  }

  Future<void> _move(Gallery from, Gallery to) async {
    if (!await moveTitle(context, from, to) || !mounted) return;
    final nav = Navigator.of(context)..pop();
    if (widget.fromSeriesPage) nav.pushReplacement(MaterialPageRoute<void>(builder: (_) => DetailScreen(to, item: app.library.byKey[to.key])));
  }

  @override
  Widget build(BuildContext context) =>
      Watch(on: [for (final k in const ['versions.', Settings.chapterPart, 'grid.titleLang', 'browse.languages', 'ui.layout']) app.settings.part(k)], builder: (context, _) => _build(context));

  Widget _build(BuildContext context) {
    final r = results;
    final gr = r == null ? null : app.copies.groupWith(loader.fetched[current.key] ?? current, r);
    if (gr != null) loader.load(gr, fresh: current.key);
    final cmp = gr == null ? null : loader.compare(gr, partial: true);
    final Widget body;
    final left = app.sources.length - 1 - (r?.length ?? 0);
    final searchingRow = _Waiting(tr('Searching {n} sources…', {'n': left}));
    if (r == null || (gr == null && searching)) {
      body = searchingRow;
    } else if (gr == null) {
      body = EmptyState(Icons.search_off, tr('No other source has it'));
    } else if (cmp == null) {
      body = _Waiting(tr('Comparing {n} sources…', {'n': gr.copies.length}));
    } else {
      final mine = loader.fetched[current.key] ?? current;
      body = Section(children: [
        for (final (g, st) in cmp.ranked)
          CopyRow(
            gallery: g,
            line: SourceLine(g.source, versionLine(st)),
            menu: g.key == current.key ? null : () => _menu(context, g, gr),
            trailing: g.key == current.key
                ? Padding(padding: const EdgeInsets.only(right: 8), child: Text(tr('Current'), style: RowText.help(context)))
                : TextButton(onPressed: () => _move(mine, g), child: Text(tr('Move here'))),
          ),
        for (final g in cmp.failed) CopyRow(gallery: g, line: SourceLine(g.source, tr('Couldn\'t compare'))),
        for (final g in cmp.waiting) CopyRow(gallery: g, line: _Waiting(tr('Loading…'))),
        if (searching && left > 0) ConstrainedBox(constraints: const BoxConstraints(minHeight: 48), child: Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8), child: searchingRow)),
      ]);
    }
    final desk = isDesktop(context);
    return Pane(
      title: tr('Compare sources'),
      subtitle: displayTitle(current),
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

enum _Check { waiting, searching, comparing, alone, best, better, moved }

class _BetterSourcesScreenState extends State<BetterSourcesScreen> {
  final loader = CopyLoader(app.copies);
  final _stop = Stop();
  final state = <String, _Check>{};
  final found = <String, ({Gallery current, (Gallery, VersionStats) best, VersionStats mine})>{};
  final movedTo = <String, Gallery>{};

  @override
  void initState() {
    super.initState();
    for (final g in widget.titles) {
      state[g.key] = _Check.waiting;
    }
    _run();
  }

  @override
  void dispose() {
    _stop.stop();
    loader.dispose();
    super.dispose();
  }

  void _set(String key, _Check c) {
    if (mounted) setState(() => state[key] = c);
  }

  Future<void> _run() async {
    for (final g in widget.titles) {
      if (!mounted) return;
      _set(g.key, _Check.searching);
      final mine = await loader.fetch(g, fresh: true) ?? g;
      if (!mounted) return;
      final r = await app.copies.searchOthers(mine, loader, stop: _stop);
      if (!mounted) return;
      final gr = app.copies.groupWith(mine, r);
      if (gr == null) {
        _set(g.key, _Check.alone);
        continue;
      }
      _set(g.key, _Check.comparing);
      await loader.load(gr, fresh: g.key);
      if (!mounted) return;
      final cmp = loader.compare(gr);
      final best = cmp?.ranked.firstOrNull;
      final ours = cmp?.ranked.where((c) => c.$1.key == g.key).firstOrNull;
      if (best == null || ours == null || best.$1.key == g.key) {
        _set(g.key, _Check.best);
        continue;
      }
      found[g.key] = (current: ours.$1, best: best, mine: ours.$2);
      _set(g.key, _Check.better);
    }
  }

  Future<void> _move(String key) async {
    final f = found[key]!;
    if (!await moveTitle(context, f.current, f.best.$1) || !mounted) return;
    setState(() {
      state[key] = _Check.moved;
      movedTo[key] = f.best.$1;
    });
  }

  @override
  Widget build(BuildContext context) {
    final done = state.values.where((c) => c.index >= _Check.alone.index).length;
    final desk = isDesktop(context);
    final rows = [
      for (final g in widget.titles)
        switch (state[g.key]!) {
          _Check.waiting => CopyRow(gallery: g, line: Text(tr('Waiting'), style: RowText.help(context))),
          _Check.searching => CopyRow(gallery: g, line: _Waiting(tr('Searching…'))),
          _Check.comparing => CopyRow(gallery: g, line: _Waiting(tr('Comparing sources…'))),
          _Check.alone => CopyRow(gallery: g, line: Text(tr('No other source has it'), style: RowText.help(context))),
          _Check.best => CopyRow(gallery: g, line: Text(tr('Already the best copy'), style: RowText.help(context)), onTap: () => openVersions(context, g)),
          _Check.moved => CopyRow(gallery: movedTo[g.key]!, line: SourceLine(movedTo[g.key]!.source, tr('Moved here'))),
          _Check.better => CopyRow(
              gallery: g,
              onTap: () => openVersions(context, g),
              line: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SourceLine(found[g.key]!.best.$1.source, versionLine(found[g.key]!.best.$2)),
                const SizedBox(height: 2),
                SourceLine(g.source, '${tr('in your library')} · ${versionLine(found[g.key]!.mine)}'),
              ]),
              trailing: TextButton(onPressed: () => _move(g.key), child: Text(tr('Move'))),
            ),
        },
    ];
    return Pane(
      title: tr('Better sources'),
      subtitle: tr('{done} of {n} checked', {'done': done, 'n': widget.titles.length}),
      onBack: () => Navigator.of(context).maybePop(),
      body: ListView(padding: withBarRoom(context, EdgeInsets.all(desk ? 28 : 16)), children: [
        Align(alignment: columnAlign(context), child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 820), child: Section(children: rows))),
      ]),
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
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                if (cover) ...[
                  Text(displayTitle(gallery), maxLines: 2, overflow: TextOverflow.ellipsis, style: RowText.title(context)),
                  const SizedBox(height: 3),
                ],
                line,
              ]),
            ),
            ?trailing,
          ]),
        ),
      ),
    );
  }
}
