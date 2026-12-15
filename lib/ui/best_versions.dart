import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/blacklist.dart';
import '../core/chapter_filter.dart';
import '../core/migrate.dart';
import '../core/query.dart';
import '../core/l10n.dart';
import '../core/models.dart';
import '../core/unscramble.dart' show imageSize;
import '../core/versions.dart';
import '../sources/source.dart';
import 'browse.dart' show sourceIcon;
import 'chapters.dart' show fetchSeries;
import 'detail_screen.dart' show DetailScreen;
import 'desktop.dart';
import 'gallery_card.dart';
import 'tokens.dart';
import 'widgets.dart';
import '../core/telemetry.dart';

/// Series pages and sample pages loaded in the last few minutes, per app: searching again, or
/// comparing a title just seen in a search, needs no new requests.
final _recent = Expando<Map<String, (DateTime, Object)>>();
const _keepFor = Duration(minutes: 10);

T? _remembered<T>(String key) {
  final m = _recent[app];
  final e = m?[key];
  if (e == null || DateTime.now().difference(e.$1) > _keepFor || e.$2 is! T) return null;
  return e.$2 as T;
}

void _remember(String key, Object value) {
  final m = _recent[app] ??= {};
  m.removeWhere((_, e) => DateTime.now().difference(e.$1) > _keepFor);
  m[key] = (DateTime.now(), value);
}

/// Fetches copies' series pages and, when page quality is compared, a sample page; once each.
class CopyLoader extends ChangeNotifier {
  /// Each copy's series page, or null when it couldn't be fetched.
  final fetched = <String, Gallery?>{};
  final probed = <String, PageProbe>{};
  final _fetches = <String, Future<Gallery?>>{}, _probes = <String, Future<void>>{};
  bool _gone = false;
  bool get quality => app.settings.b('versions.quality');

  /// [g]'s series page, once. [fresh]: again even when [g] has chapters (a library copy's may be
  /// old). Null when it couldn't be fetched.
  Future<Gallery?> fetch(Gallery g, {bool fresh = false}) => _fetches[g.key] ??= () async {
        final src = app.sources[g.source];
        Gallery? d = src == null ? null : g;
        if (src != null && g.isSeries && (fresh || g.chapters.isEmpty)) {
          d = fresh ? null : _remembered<Gallery>('series ${g.key}');
          if (d == null) {
            try {
              d = await fetchSeries(src, g);
              _remember('series ${g.key}', d);
            } catch (_) {
              d = null;
            }
          }
        }
        fetched[g.key] = d;
        _changed();
        return d;
      }();

  /// Whether [g]'s series page is in, or failed.
  bool has(Gallery g) => fetched.containsKey(g.key);

  Future<void> _probe(Gallery d) => _probes[d.key] ??= () async {
        final src = app.sources[d.source];
        if (src == null) return;
        final p = probed[d.key] = _remembered<PageProbe>('probe ${d.key}') ?? await probePages(src, d);
        _remember('probe ${d.key}', p);
        _changed();
      }();

  /// Everything [compare] needs for [gr].
  Future<void> load(VersionGroup gr, {String? fresh}) => Future.wait([
        for (final g in gr.copies)
          fetch(g, fresh: g.key == fresh).then((d) => d != null && quality ? _probe(d) : null),
      ]);

  /// The copy and its stats, or null while either is on its way; failed fetches have no stats.
  (Gallery, VersionStats?)? copy(Gallery g) {
    if (!fetched.containsKey(g.key)) return null;
    final d = fetched[g.key];
    if (d == null) return (g, null);
    if (quality && !probed.containsKey(g.key)) {
      _probe(d); // turned on after it loaded
      return null;
    }
    final probe = quality ? probed[g.key] : null;
    final kept = _stats[g.key];
    if (kept != null && identical(kept.$1, d) && identical(kept.$2, probe)) return (d, kept.$3);
    final st = versionStats(d, app.settings.chapterFilterFor(d.key), probe: probe, languages: myLanguages());
    _stats[g.key] = (d, probe, st);
    return (d, st);
  }

  /// Each copy's stats while its page, probe and the settings stay the same: every rebuild
  /// counted every copy's chapters again, a quarter of the UI thread in an all-sources search.
  final _stats = <String, (Gallery, PageProbe?, VersionStats)>{};
  final _settings = app.settings;

  CopyLoader() {
    _settings.addListener(_stats.clear);
  }

  /// Best first, the copies that couldn't be compared, and those still loading. Null until all
  /// are in or, with [partial], until two are: a slow source shouldn't hold up the rest.
  ({List<(Gallery, VersionStats)> ranked, List<Gallery> failed, List<Gallery> waiting})? compare(VersionGroup gr, {bool partial = false}) {
    final all = [for (final g in gr.copies) (g, copy(g))];
    final waiting = [for (final (g, k) in all) if (k == null) g];
    final known = [for (final (_, k) in all) ?k];
    if (waiting.isNotEmpty && (!partial || known.length < 2)) return null;
    final s = app.settings;
    final ranking = VersionRanking(
        by: s.s('versions.rank'), prefer: sourceList(s.s('versions.prefer')), avoid: sourceList(s.s('versions.avoid')), languages: myLanguages(chapters: true));
    return (
      ranked: rankVersions([for (final k in known) if (k.$2 case final st?) (k.$1, st)], ranking,
          nameOf: (id) => app.sources[id]?.name ?? id, languagesOf: (id) => app.sources[id]?.languages ?? const []),
      failed: [for (final k in known) if (k.$2 == null) k.$1],
      waiting: waiting,
    );
  }

  void _changed() {
    if (!_gone) notifyListeners();
  }

  @override
  void dispose() {
    _gone = true;
    _settings.removeListener(_stats.clear);
    super.dispose();
  }
}

/// Browse's My languages as base codes; with [chapters], Chapter languages first when set.
Set<String> myLanguages({bool chapters = false}) {
  final own = chapters ? parseLanguages(app.settings.s('chapters.languages')) : const <String>{};
  return {for (final l in own.isNotEmpty ? own : app.settings.browseLanguages) baseLanguage(l)};
}

bool _shown(Gallery g) => app.settings.verdict(g, 'browse').action != BlAction.hide;

/// Results with the first [depth] replaced by their series pages, which list alternative titles
/// (search results seldom do: "So I'm a Spider, So What" is "Kumo Desu ga, Nani ka?" only there).
/// [ready] is false while some are on their way.
({List<Gallery> items, bool ready}) withSeriesPages(List<Gallery> items, CopyLoader loader, int depth) {
  var ready = true;
  final out = <Gallery>[];
  for (final (i, g) in items.indexed) {
    if (i >= depth) {
      out.add(g);
      continue;
    }
    loader.fetch(g);
    if (!loader.has(g)) ready = false;
    final d = loader.fetched[g.key] ?? g;
    if (_shown(d)) out.add(d);
  }
  return (items: out, ready: ready);
}

/// [g] (its series page) searched on every other source by its title, and on those where that
/// found nothing like it, by its alternative title: source id → results, the first few as series
/// pages, hidden ones left out.
/// [each] gets each source's results as they come.
Future<Map<String, List<Gallery>>> searchOthers(Gallery g, CopyLoader loader, {void Function(String source, List<Gallery> results)? each}) async {
  final depth = app.settings.d('versions.depth').round(), keys = titleKeys(g);
  final alt = g.titleAlt.split(RegExp(r'\s*[;|\n]\s*')).where((t) => titleKey(t) != titleKey(g.title) && RegExp(r'^[\x20-\x7E]{3,}$').hasMatch(t)).firstOrNull;
  Future<List<Gallery>> one(Source s, String text) async {
    final r = await s.search(SearchQuery(text: text));
    final items = r.items.where(_shown).toList();
    final opened = await Future.wait([for (final x in items.take(depth)) loader.fetch(x).then((d) => d ?? x)]);
    return [...opened, ...items.skip(depth)].where(_shown).toList();
  }

  final out = <String, List<Gallery>>{};
  await Future.wait([
    for (final s in app.sources.values)
      if (s.id != g.source)
        () async {
          var list = await one(s, g.title).catchError((Object _) => <Gallery>[]);
          if (alt != null && !list.any((x) => titleKeys(x).any(keys.contains))) {
            list = [...list, ...await one(s, alt).catchError((Object _) => <Gallery>[])];
          }
          out[s.id] = list;
          each?.call(s.id, list);
        }(),
  ]);
  return out;
}

/// The copies of [g] among [others], [g] first; null when no other source has it.
VersionGroup? groupWith(Gallery g, Map<String, List<Gallery>> others) =>
    groupVersions({g.source: [g], ...others}, apart: app.settings.versionsApart).where((gr) => gr.copies.any((c) => c.key == g.key)).firstOrNull;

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
  final m = migrate(from, to, filesKept: saved);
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
  const BestVersions(this.results, {super.key});
  @override
  State<BestVersions> createState() => _BestVersionsState();
}

class _BestVersionsState extends State<BestVersions> with AutomaticKeepAliveClientMixin, RebuildWhenShown {
  // In a lazy list: scrolled away, it would forget the series pages it loaded.
  @override
  bool get wantKeepAlive => true;

  final loader = CopyLoader();
  final open = <String>{};

  @override
  void initState() {
    super.initState();
    loader.addListener(_update);
  }

  void _update() => whenShown(() {});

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
      final r = withSeriesPages(value, loader, depth);
      results[key] = r.items;
      ready = ready && r.ready;
    }
    final groups = _groups(results, s.versionsApart).take(s.d('versions.count').round()).toList();
    if (groups.isEmpty && ready) return const SizedBox.shrink();
    for (final gr in groups) {
      loader.load(gr);
    }
    return Section(
      title: tr('Best versions'),
      children: [
        for (final gr in groups) _group(context, gr),
        if (!ready)
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8), child: _Waiting(tr('Comparing sources…')))),
      ],
    );
  }

  Widget _group(BuildContext context, VersionGroup gr) {
    // The row is there from the first answer; what's known fills it in, so nothing below moves.
    final cmp = loader.compare(gr, partial: true);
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
    final expanded = open.contains(gr.key);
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
          SourceStrip(gr.copies, loaded: (g) => loader.copy(g)?.$2 != null, best: best?.$1.key),
        ]),
        menu: () => _menu(context, head, gr),
        trailing: others.isEmpty
            ? null
            : Tooltip(
                message: [
                  plural(others.length, '1 other source', '{n} other sources'),
                  if (waiting > 0) plural(waiting, '1 still loading', '{n} still loading'),
                ].join(' · '),
                child: TextButton.icon(
                  onPressed: () => setState(() => expanded ? open.remove(gr.key) : open.add(gr.key)),
                  icon: waiting > 0 ? const Spinner(size: 14) : Icon(expanded ? Icons.expand_less : Icons.expand_more),
                  label: Text('+${others.length}'),
                ),
              ),
      ),
      if (expanded)
        for (final (g, line) in others)
          CopyRow(gallery: g, cover: false, line: line, menu: cmp == null || cmp.waiting.contains(g) ? null : () => _menu(context, g, gr)),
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
  final loader = CopyLoader();
  Map<String, List<Gallery>>? results;
  bool searching = true;
  late final Gallery current = widget.gallery;

  @override
  void initState() {
    super.initState();
    loader.addListener(() => setState(() {}));
    loader.fetch(current, fresh: true).then((d) {
      if (mounted) setState(() => results = {});
      return searchOthers(d ?? current, loader, each: (id, l) {
        if (mounted) setState(() => results = {...?results, id: l});
      });
    }).then((r) {
      if (mounted) setState(() => searching = false);
    });
  }

  @override
  void dispose() {
    loader.dispose();
    super.dispose();
  }

  Future<void> _move(Gallery from, Gallery to) async {
    if (!await moveTitle(context, from, to) || !mounted) return;
    final nav = Navigator.of(context)..pop();
    if (widget.fromSeriesPage) nav.pushReplacement(MaterialPageRoute<void>(builder: (_) => DetailScreen(to, item: app.library.byKey[to.key])));
  }

  @override
  Widget build(BuildContext context) {
    final r = results;
    final gr = r == null ? null : groupWith(loader.fetched[current.key] ?? current, r);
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
  final loader = CopyLoader();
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
      final r = await searchOthers(mine, loader);
      if (!mounted) return;
      final gr = groupWith(mine, r);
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

/// Loads one page of [g] (a series: of its latest chapter in the user's languages) through the
/// image cache, as the reader would, so reading it later costs nothing more.
Future<PageProbe> probePages(Source src, Gallery g) async {
  const unknown = (px: 0, broken: false, slow: false);
  Future<PageProbe> run() async {
    var target = g;
    if (g.isSeries) {
      final c = sampleChapter(g, app.settings.chapterFilterFor(g.key));
      if (c == null) return unknown;
      target = await src.chapter(g, c.id);
    }
    for (final i in samplePages(target.pages)) {
      try {
        final took = Stopwatch()..start();
        final bytes = await app.images.get('${target.key}#$i', (a) => src.pageUrl(target, i, attempt: a), fix: src.fixPage, check: () => src.listedPageUrl(target, i));
        final size = imageSize(bytes);
        return (px: size == null ? 0 : math.min(size.width, size.height), broken: false, slow: took.elapsed > const Duration(seconds: 6));
      } catch (_) {
        // Next candidate.
      }
    }
    return (px: 0, broken: true, slow: false);
  }

  try {
    return await run().timeout(const Duration(seconds: 45), onTimeout: () => (px: 0, broken: false, slow: true));
  } catch (_) {
    return (px: 0, broken: true, slow: false);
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
  Widget build(BuildContext context) {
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
