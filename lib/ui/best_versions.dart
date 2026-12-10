import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/chapter_filter.dart';
import '../core/l10n.dart';
import '../core/models.dart';
import '../core/unscramble.dart' show imageSize;
import '../core/versions.dart';
import '../sources/source.dart';
import 'browse.dart' show sourceIcon;
import 'chapters.dart' show fetchSeries;
import 'desktop.dart';
import 'gallery_card.dart';
import 'tokens.dart';
import 'widgets.dart';

/// The best copy of each title several sources have, above an all-sources search's rows.
class BestVersions extends StatefulWidget {
  /// Source id → its shown results, in order; sources still searching are absent.
  final Map<String, List<Gallery>> results;
  const BestVersions(this.results, {super.key});
  @override
  State<BestVersions> createState() => _BestVersionsState();
}

class _BestVersionsState extends State<BestVersions> {
  /// Each copy's series page, or null when it couldn't be fetched.
  final fetched = <String, Gallery?>{};
  final probed = <String, PageProbe>{};
  final asked = <String>{}, probing = <String>{};
  final open = <String>{};
  bool get _quality => app.settings.b('versions.quality');

  void _fetch(Gallery g) {
    final src = app.sources[g.source];
    if (src == null || !asked.add(g.key)) return;
    if (!g.isSeries || g.chapters.isNotEmpty) {
      fetched[g.key] = g;
      _probe(g);
      return;
    }
    fetchSeries(src, g).then((d) {
      if (!mounted) return;
      setState(() => fetched[g.key] = d);
      _probe(d);
    }, onError: (Object _) {
      if (mounted) setState(() => fetched[g.key] = null);
    });
  }

  void _probe(Gallery g) {
    final src = app.sources[g.source];
    if (!_quality || src == null || !probing.add(g.key)) return;
    probePages(src, g).then((p) {
      if (mounted) setState(() => probed[g.key] = p);
    });
  }

  /// The copy and its stats, or null while either is on its way; failed fetches have no stats.
  (Gallery, VersionStats?)? _copy(Gallery g) {
    if (!fetched.containsKey(g.key)) return null;
    final d = fetched[g.key];
    if (d == null) return (g, null);
    if (_quality && !probed.containsKey(g.key)) {
      _probe(d); // turned on meanwhile
      return null;
    }
    return (d, versionStats(d, app.settings.chapterFilterFor(d.key), probe: _quality ? probed[g.key] : null));
  }

  void _split(Gallery g, VersionGroup gr) {
    final before = app.settings.versionsApart;
    app.settings.versionsApart = {...before, for (final c in gr.copies) if (c.key != g.key) apartKey(c, g)};
    toast(context, tr('Kept apart from the others'), undo: () => app.settings.versionsApart = before);
  }

  @override
  Widget build(BuildContext context) {
    final s = app.settings;
    final groups = groupVersions(widget.results, apart: s.versionsApart).take(s.d('versions.count').round()).toList();
    if (groups.isEmpty) return const SizedBox.shrink();
    for (final gr in groups) {
      gr.copies.forEach(_fetch);
    }
    final ranking = VersionRanking(by: s.s('versions.rank'), prefer: sourceList(s.s('versions.prefer')), avoid: sourceList(s.s('versions.avoid')));
    return Section(
      title: tr('Best versions'),
      children: [for (final gr in groups) _group(context, gr, ranking)],
    );
  }

  Widget _group(BuildContext context, VersionGroup gr, VersionRanking ranking) {
    final known = [for (final g in gr.copies) _copy(g)];
    if (known.contains(null)) {
      return _Row(
        gallery: gr.copies.first,
        cover: true,
        line: Row(children: [
          const Spinner(size: 14),
          const SizedBox(width: 8),
          Flexible(child: Text(tr('Comparing {n} sources…', {'n': gr.copies.length}), style: RowText.help(context))),
        ]),
      );
    }
    final ok = [for (final k in known) if (k!.$2 case final st?) (k.$1, st)];
    final failed = [for (final k in known) if (k!.$2 == null) k.$1];
    final ranked = rankVersions(ok, ranking, nameOf: (id) => app.sources[id]?.name ?? id);
    final best = ranked.isNotEmpty ? ranked.first : null;
    final others = [
      for (final r in ranked.skip(1)) (r.$1, versionLine(r.$2)),
      for (final g in failed) (g, tr('Couldn\'t compare')),
    ];
    final expanded = open.contains(gr.key);
    final head = best?.$1 ?? gr.copies.first;
    List<MenuAct> menu(Gallery g) => [
          MenuAct(tr('Open'), () => openDetail(context, g, item: app.library.byKey[g.key]), icon: Icons.open_in_new),
          MenuAct(tr('Not the same title'), () => _split(g, gr), icon: Icons.call_split),
        ];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _Row(
        gallery: head,
        cover: true,
        line: _SourceLine(head.source, best == null ? tr('Couldn\'t compare') : versionLine(best.$2)),
        menu: () => menu(head),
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
        for (final (g, line) in others) _Row(gallery: g, cover: false, line: _SourceLine(g.source, line), menu: () => menu(g)),
    ]);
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

class _SourceLine extends StatelessWidget {
  final String source, text;
  const _SourceLine(this.source, this.text);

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

class _Row extends StatelessWidget {
  final Gallery gallery;
  final bool cover;
  final Widget line;
  final Widget? trailing;
  final List<MenuAct> Function()? menu;
  const _Row({required this.gallery, required this.cover, required this.line, this.trailing, this.menu});

  @override
  Widget build(BuildContext context) {
    const coverW = 44.0;
    final item = app.library.byKey[gallery.key];
    return InkWell(
      onTap: () => openDetail(context, gallery, item: item),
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
