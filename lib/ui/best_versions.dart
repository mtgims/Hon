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
import 'chapters.dart' show fetchSeries, savedSeries;
import 'detail_screen.dart' show DetailScreen;
import 'desktop.dart';
import 'gallery_card.dart';
import 'tokens.dart';
import 'widgets.dart';

/// Fetches each copy's series page and, when page quality is compared, a sample page; once each.
class CopyLoader extends ChangeNotifier {
  /// Each copy's series page, or null when it couldn't be fetched.
  final fetched = <String, Gallery?>{};
  final probed = <String, PageProbe>{};
  final _jobs = <String, Future<void>>{};
  bool _gone = false;
  bool get quality => app.settings.b('versions.quality');

  /// Loads [g] once. [fresh]: its series page again even when [g] has chapters (a library copy's
  /// may be old).
  Future<void> want(Gallery g, {bool fresh = false}) => _jobs[g.key] ??= _load(g, fresh);

  Future<void> load(VersionGroup gr, {String? fresh}) => Future.wait([for (final g in gr.copies) want(g, fresh: g.key == fresh)]);

  Future<void> _load(Gallery g, bool fresh) async {
    final src = app.sources[g.source];
    if (src == null) {
      fetched[g.key] = null;
      return;
    }
    Gallery d = g;
    if (g.isSeries && (fresh || g.chapters.isEmpty)) {
      try {
        d = await fetchSeries(src, g);
      } catch (_) {
        fetched[g.key] = null;
        return _changed();
      }
    }
    if (_gone) return;
    fetched[g.key] = d;
    _changed();
    if (quality) {
      probed[g.key] = await probePages(src, d);
      _changed();
    }
  }

  /// The copy and its stats, or null while either is on its way; failed fetches have no stats.
  (Gallery, VersionStats?)? copy(Gallery g) {
    if (!fetched.containsKey(g.key)) return null;
    final d = fetched[g.key];
    if (d == null) return (g, null);
    if (quality && !probed.containsKey(g.key)) {
      // Turned on after it loaded.
      if (_jobs[g.key] case final job?) {
        _jobs[g.key] = job.then((_) async {
          final src = app.sources[g.source];
          if (src != null && !probed.containsKey(g.key)) probed[g.key] = await probePages(src, d);
          _changed();
        });
      }
      return null;
    }
    return (d, versionStats(d, app.settings.chapterFilterFor(d.key), probe: quality ? probed[g.key] : null));
  }

  /// Best first, and the copies that couldn't be compared; null while any is loading.
  ({List<(Gallery, VersionStats)> ranked, List<Gallery> failed})? compare(VersionGroup gr) {
    final known = [for (final g in gr.copies) copy(g)];
    if (known.contains(null)) return null;
    final s = app.settings;
    final ranking = VersionRanking(by: s.s('versions.rank'), prefer: sourceList(s.s('versions.prefer')), avoid: sourceList(s.s('versions.avoid')));
    return (
      ranked: rankVersions([for (final k in known) if (k!.$2 case final st?) (k.$1, st)], ranking, nameOf: (id) => app.sources[id]?.name ?? id),
      failed: [for (final k in known) if (k!.$2 == null) k.$1],
    );
  }

  void _changed() {
    if (!_gone) notifyListeners();
  }

  @override
  void dispose() {
    _gone = true;
    super.dispose();
  }
}

/// [g]'s title searched on every other source: source id → results, hidden ones left out.
Future<Map<String, List<Gallery>>> searchOthers(Gallery g) async {
  final out = <String, List<Gallery>>{};
  await Future.wait([
    for (final s in app.sources.values)
      if (s.id != g.source)
        s.search(SearchQuery(text: g.title)).then((r) {
          out[s.id] = [for (final x in r.items) if (app.settings.verdict(x, 'browse').action != BlAction.hide) x];
        }, onError: (Object _) {}),
  ]);
  return out;
}

/// The copies of [g] among [others], [g] first; null when no other source has it.
VersionGroup? groupWith(Gallery g, Map<String, List<Gallery>> others) =>
    groupVersions({g.source: [g], ...others}, apart: app.settings.versionsApart).where((gr) => gr.copies.any((c) => c.key == g.key)).firstOrNull;

/// Moves the library's [from] to [to] (a series page with chapters) after asking. Undo in the toast.
Future<bool> moveTitle(BuildContext context, Gallery from, Gallery to) async {
  final site = app.sources[to.source]?.name ?? to.source;
  final saved = savedSeries(from.key) != null;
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

class _BestVersionsState extends State<BestVersions> {
  final loader = CopyLoader();
  final open = <String>{};

  @override
  void initState() {
    super.initState();
    loader.addListener(_update);
  }

  void _update() => setState(() {});

  @override
  void dispose() {
    loader.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = app.settings;
    final groups = groupVersions(widget.results, apart: s.versionsApart).take(s.d('versions.count').round()).toList();
    if (groups.isEmpty) return const SizedBox.shrink();
    for (final gr in groups) {
      loader.load(gr);
    }
    return Section(
      title: tr('Best versions'),
      children: [for (final gr in groups) _group(context, gr)],
    );
  }

  Widget _group(BuildContext context, VersionGroup gr) {
    final cmp = loader.compare(gr);
    if (cmp == null) return _Comparing(gr);
    final best = cmp.ranked.firstOrNull;
    final others = [
      for (final r in cmp.ranked.skip(1)) (r.$1, versionLine(r.$2)),
      for (final g in cmp.failed) (g, tr('Couldn\'t compare')),
    ];
    final expanded = open.contains(gr.key);
    final head = best?.$1 ?? gr.copies.first;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      CopyRow(
        gallery: head,
        line: SourceLine(head.source, best == null ? tr('Couldn\'t compare') : versionLine(best.$2)),
        menu: () => _menu(context, head, gr),
        trailing: others.isEmpty
            ? null
            : Tooltip(
                message: plural(others.length, '1 other source', '{n} other sources'),
                child: TextButton.icon(
                  onPressed: () => setState(() => expanded ? open.remove(gr.key) : open.add(gr.key)),
                  icon: Icon(expanded ? Icons.expand_less : Icons.expand_more),
                  label: Text('+${others.length}'),
                ),
              ),
      ),
      if (expanded)
        for (final (g, line) in others) CopyRow(gallery: g, cover: false, line: SourceLine(g.source, line), menu: () => _menu(context, g, gr)),
    ]);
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

class _Comparing extends StatelessWidget {
  final VersionGroup gr;
  const _Comparing(this.gr);
  @override
  Widget build(BuildContext context) => CopyRow(gallery: gr.copies.first, line: _Waiting(tr('Comparing {n} sources…', {'n': gr.copies.length})));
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
  late final Gallery current = widget.gallery;

  @override
  void initState() {
    super.initState();
    loader.addListener(() => setState(() {}));
    searchOthers(current).then((r) {
      if (mounted) setState(() => results = r);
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
    final gr = r == null ? null : groupWith(current, r);
    if (gr != null) loader.load(gr, fresh: current.key);
    final cmp = gr == null ? null : loader.compare(gr);
    final Widget body;
    if (r == null) {
      body = _Waiting(tr('Searching {n} sources…', {'n': app.sources.length - 1}));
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
      final r = await searchOthers(g);
      if (!mounted) return;
      final gr = groupWith(g, r);
      if (gr == null) {
        _set(g.key, _Check.alone);
        continue;
      }
      _set(g.key, _Check.comparing);
      await loader.load(gr, fresh: g.key);
      if (!mounted) return;
      final cmp = loader.compare(gr);
      final best = cmp?.ranked.firstOrNull;
      final mine = cmp?.ranked.where((c) => c.$1.key == g.key).firstOrNull;
      if (best == null || mine == null || best.$1.key == g.key) {
        _set(g.key, _Check.best);
        continue;
      }
      found[g.key] = (current: mine.$1, best: best, mine: mine.$2);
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
        final bytes = await app.images.get('${target.key}#$i', (a) => src.pageUrl(target, i, attempt: a), fix: src.fixPage);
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
