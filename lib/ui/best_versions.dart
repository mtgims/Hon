import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/chapter_filter.dart';
import '../core/l10n.dart';
import '../core/models.dart';
import '../core/versions.dart';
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
  final asked = <String>{};
  final open = <String>{};

  void _fetch(Gallery g) {
    if (!g.isSeries || g.chapters.isNotEmpty || !asked.add(g.key)) return;
    final src = app.sources[g.source];
    if (src == null) return;
    fetchSeries(src, g).then((d) {
      if (mounted) setState(() => fetched[g.key] = d);
    }, onError: (Object _) {
      if (mounted) setState(() => fetched[g.key] = null);
    });
  }

  /// The copy as known so far, or null while it's fetched; failed ones are dropped.
  (Gallery, bool)? _copy(Gallery g) {
    if (!g.isSeries || g.chapters.isNotEmpty) return (g, true);
    if (!fetched.containsKey(g.key)) return null;
    final d = fetched[g.key];
    return d == null ? (g, false) : (d, true);
  }

  @override
  Widget build(BuildContext context) {
    final s = app.settings;
    final groups = groupVersions(widget.results).take(s.d('versions.count').round()).toList();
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
    final ok = [for (final k in known) if (k!.$2) (k.$1, versionStats(k.$1, app.settings.chapterFilterFor(k.$1.key)))];
    final failed = [for (final k in known) if (!k!.$2) k.$1];
    final ranked = rankVersions(ok, ranking, nameOf: (id) => app.sources[id]?.name ?? id);
    final best = ranked.isNotEmpty ? ranked.first : null;
    final others = [
      for (final r in ranked.skip(1)) (r.$1, versionLine(r.$2)),
      for (final g in failed) (g, tr('Couldn\'t compare')),
    ];
    final expanded = open.contains(gr.key);
    final head = best?.$1 ?? gr.copies.first;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _Row(
        gallery: head,
        cover: true,
        line: _SourceLine(head.source, best == null ? tr('Couldn\'t compare') : versionLine(best.$2)),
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
        for (final (g, line) in others) _Row(gallery: g, cover: false, line: _SourceLine(g.source, line)),
    ]);
  }
}

/// "142 chapters · up to 145 · no gaps · EN · updated 2 days ago".
String versionLine(VersionStats s) {
  String num(double n) => n == n.roundToDouble() ? '${n.round()}' : '$n';
  final now = DateTime.now();
  return [
    if (s.chapters > 0) plural(s.chapters, '1 chapter', '{n} chapters') else if (s.pages > 0) plural(s.pages, '1 page', '{n} pages'),
    if (s.last case final l? when l.floor() > s.chapters) tr('up to {n}', {'n': num(l)}),
    if (s.chapters > 1 && s.last != null) s.missing == 0 ? tr('no gaps') : plural(s.missing, '1 missing', '{n} missing'),
    if (s.language.isNotEmpty) s.language.toUpperCase(),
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
  const _Row({required this.gallery, required this.cover, required this.line, this.trailing});

  @override
  Widget build(BuildContext context) {
    const coverW = 44.0;
    final item = app.library.byKey[gallery.key];
    return InkWell(
      onTap: () => openDetail(context, gallery, item: item),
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
