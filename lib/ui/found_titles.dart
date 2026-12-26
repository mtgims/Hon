import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/l10n.dart';
import '../core/models.dart';
import '../core/search_session.dart';
import '../core/settings.dart' show Settings;
import '../sources/source.dart';
import 'beside.dart';
import 'best_versions.dart' show SourceName;
import 'browse.dart' show sourceIcon;
import 'chapter_filter_sheet.dart' show languageName;
import 'feed.dart';
import 'gallery_card.dart';
import 'kit/kit.dart';
import 'picked_title.dart';
import 'settings_screen.dart' show openSettings;
import 'tokens.dart';
import 'widgets.dart';

/// An all-sources search on a wide desktop: one list with each title once, the sources that have
/// it beside the one picked.
class FoundTitles extends StatefulWidget {
  const FoundTitles(this.session, {super.key, required this.pick, required this.leftOut, required this.offer});
  final SearchSession session;
  final Pick pick;

  /// Adult sources not asked.
  final int leftOut;

  /// Looks in the catalogue instead; null when there's nothing to look for there.
  final VoidCallback? offer;
  @override
  State<FoundTitles> createState() => _FoundTitlesState();
}

class _FoundTitlesState extends State<FoundTitles> {
  final selection = Selection();
  final _scroll = ScrollController();

  SearchSession get session => widget.session;

  @override
  void initState() {
    super.initState();
    session.listTitles();
  }

  @override
  void dispose() {
    selection.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// The first title until one is picked, then that one, by its key now.
  void _keepPick(List<FoundTitle> titles) {
    final pick = widget.pick;
    if (!pick.asked) {
      if (titles.firstOrNull case final t?) pick.offer(t.key, FoundIn(session, t.key, t.head));
    } else if (pick.item case FoundIn(:final gallery, key: final was) when was == pick.key) {
      final now = titles.any((t) => t.key == was) ? was : session.titleWith(gallery)?.key;
      if (now != null && now != was) pick.follow(now, FoundIn(session, now, gallery));
    }
  }

  @override
  Widget build(BuildContext context) => WidthBuilder(
        builder: (context, width) => Watch(
          on: [session.part(SearchSession.titlesPart), session.part(SearchSession.nothingPart), for (final k in const ['grid.', 'bl.showCount', 'ui.layout']) app.settings.part(k)],
          builder: (context, _) => _build(context, width - 48),
        ),
      );

  Widget _build(BuildContext context, double width) {
    final titles = session.titles, columns = _Columns(width, by: titles.any((t) => _by(t.head).isNotEmpty));
    _keepPick(titles);
    selection.order = [for (final t in titles) t.head.key];
    final failed = _Failed(session);
    final p = Palette(context);
    if (titles.isEmpty) {
      return CustomScrollView(slivers: [
        SliverToBoxAdapter(child: _Status(session)),
        SliverToBoxAdapter(child: failed),
        SliverToBoxAdapter(
          child: Watch(
            on: [session.part(SearchSession.answersPart), session.part(SearchSession.nothingPart)],
            builder: (context, _) => session.nothing
                ? EmptyState(Icons.search_off, tr('Nothing found'),
                    action: widget.offer == null ? null : FilledButton.tonal(onPressed: widget.offer, child: Text(tr('Search the catalogue'))))
                : session.hidden > 0 && session.answered == session.sources.length
                    ? EmptyState(Icons.filter_alt_outlined, tr('Only titles your filters hide'))
                    : const SizedBox(),
          ),
        ),
        SliverToBoxAdapter(child: _foot(context)),
      ]);
    }
    return SelectionScope(
      selection: selection,
      actions: (context) => foundActions(context, [for (final t in titles) if (selection.keys.contains(t.head.key)) t.head], selection),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _Status(session),
        columns.head(context),
        Expanded(
          child: GalleryGrid(
            titles.length,
            (i) => _row(titles[i], columns),
            controller: _scroll,
            rowHeight: columns.height(context),
            top: [SliverToBoxAdapter(child: failed)],
            footer: Watch(
              on: [session.part(SearchSession.answersPart)],
              builder: (context, _) => Column(children: [
                if (session.hidden case final n when n > 0 && app.settings.b('bl.showCount'))
                  Padding(padding: const EdgeInsets.all(12), child: Text(tr('{n} hidden by your settings', {'n': n}), style: TextStyle(color: p.muted))),
                _foot(context),
              ]),
            ),
          ),
        ),
      ]),
    );
  }

  Widget _foot(BuildContext context) => widget.leftOut == 0
      ? const SizedBox()
      : Center(
          child: TextButton(
            onPressed: () => openSettings('Filter behavior'),
            child: Text(plural(widget.leftOut, '1 adult source left out', '{n} adult sources left out')),
          ),
        );

  Widget _row(FoundTitle listed, _Columns columns) => Watch(
        key: ValueKey(listed.key),
        on: [session.part(SearchSession.titlePart(listed.key)), for (final k in const [...Settings.filterParts, 'grid.titleLang']) app.settings.part(k)],
        builder: (context, _) {
          final t = session.title(listed.key) ?? listed, g = t.head;
          return GalleryCard(
            g,
            selection: selection,
            pick: widget.pick,
            pickAs: (t.key, FoundIn(session, t.key, g)),
            row: (context, cover, name) => columns.row(context, t, cover, name),
          );
        },
      );
}

List<String> _by(Gallery g) => g.tagsIn('artist').isNotEmpty ? g.tagsIn('artist') : g.tagsIn('author');

/// How many titles there are, and how far the search is.
class _Status extends StatelessWidget {
  const _Status(this.session);
  final SearchSession session;

  @override
  Widget build(BuildContext context) => Watch(
        on: [session.part(SearchSession.titlesPart), session.part(SearchSession.answersPart)],
        builder: (context, _) {
          final left = session.sources.length - session.answered, n = session.titles.length;
          return Padding(
            padding: const EdgeInsets.fromLTRB(24, 10, 24, 8),
            child: Row(children: [
              // Its room stays, so the words don't move once it's gone.
              SizedBox.square(dimension: 14, child: left > 0 ? const Spinner(size: 14) : null),
              const SizedBox(width: Gaps.min),
              Expanded(
                child: Text(
                  [
                    if (n > 0) plural(n, '1 title', '{n} titles'),
                    left > 0 ? tr('Searching {n} sources…', {'n': left}) : plural(session.sources.length, '1 source', '{n} sources'),
                  ].join(' · '),
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Palette(context).muted),
                ),
              ),
            ]),
          );
        },
      );
}

/// The sources whose search failed: each one while they're few, else behind their count.
class _Failed extends StatefulWidget {
  const _Failed(this.session);
  final SearchSession session;
  @override
  State<_Failed> createState() => _FailedState();
}

class _FailedState extends State<_Failed> {
  static const _few = 2;
  var _open = false;

  @override
  Widget build(BuildContext context) => Watch(
        on: [widget.session.part(SearchSession.answersPart)],
        builder: (context, _) {
          final failed = widget.session.failed;
          if (failed.isEmpty) return const SizedBox();
          final many = failed.length > _few;
          return Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (many)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton.icon(
                    icon: Icon(_open ? Icons.expand_less : Icons.expand_more, size: 18),
                    label: Text(tr('{n} sources failed', {'n': failed.length})),
                    onPressed: () => setState(() => _open = !_open),
                  ),
                ),
              if (!many || _open)
                for (final (s, e) in failed) _row(context, s, e),
            ]),
          );
        },
      );

  Widget _row(BuildContext context, Source s, Object e) {
    void retry() => widget.session.retry(s);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(children: [
        sourceIcon(s, size: 24),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(s.name, style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
            Text('$e', maxLines: 2, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Palette(context).s.error)),
          ]),
        ),
        const SizedBox(width: 12),
        if (checkSourceOf(e) case final id?) openCheckButton(id, retry) else TextButton(onPressed: retry, child: Text(tr('Retry'))),
      ]),
    );
  }
}

/// The columns, as many as [width] has room for.
class _Columns {
  const _Columns(this.width, {required this.by});
  final double width;

  /// Whether any title says whose it is: most sites' results don't.
  final bool by;

  static const _thumb = 44.0, _author = 140.0, _languages = 104.0, _chapters = 88.0, _best = 150.0, _sources = 72.0, _gap = 16.0;
  bool get author => by && width >= 720;
  bool get best => width >= 560;
  bool get languages => width >= 660;

  double height(BuildContext context) => measureText(context, 'Ag', Theme.of(context).textTheme.bodyMedium).height * 2 + 32;

  Widget _cells({Widget? thumb, required Widget title, required Widget author, required Widget languages, required Widget chapters, required Widget best, required Widget sources}) => Row(children: [
        const SizedBox(width: 8),
        SizedBox(width: _thumb, child: thumb),
        const SizedBox(width: _gap),
        Expanded(child: title),
        if (this.author) ...[const SizedBox(width: _gap), SizedBox(width: _author, child: author)],
        if (this.languages) ...[const SizedBox(width: _gap), SizedBox(width: _languages, child: languages)],
        const SizedBox(width: _gap),
        SizedBox(width: _chapters, child: chapters),
        if (this.best) ...[const SizedBox(width: _gap), SizedBox(width: _best, child: best)],
        const SizedBox(width: _gap),
        SizedBox(width: _sources, child: sources),
        const SizedBox(width: 8),
      ]);

  Widget head(BuildContext context) {
    final style = Theme.of(context).textTheme.labelLarge?.copyWith(color: Palette(context).muted);
    Widget name(String s) => Text(s, maxLines: 1, overflow: TextOverflow.ellipsis, style: style);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 4),
      child: _cells(title: name(tr('Title')), author: name(tr('Artist')), languages: name(tr('Languages')), chapters: name(tr('Chapters')), best: name(tr('Best copy')), sources: name(tr('Sources'))),
    );
  }

  /// "EN · ES · FR +4", all of them by name when pointed at.
  Widget _languagesOf(FoundTitle t, TextStyle? style) {
    const most = 3;
    final l = t.languages, rest = l.length - most;
    if (l.isEmpty) return const SizedBox();
    return Tooltip(
      message: l.map(languageName).join(', '),
      child: Text('${l.take(most).map((x) => x.toUpperCase()).join(' · ')}${rest > 0 ? ' +$rest' : ''}', maxLines: 1, overflow: TextOverflow.ellipsis, style: style),
    );
  }

  Widget row(BuildContext context, FoundTitle t, Widget cover, String name) {
    final p = Palette(context), g = t.head, style = Theme.of(context).textTheme.bodyMedium, muted = style?.copyWith(color: p.muted);
    final n = t.row?.stats?.chapters ?? g.chapters.length;
    final said = !g.isSeries && g.pages > 0 ? '${g.pages}p' : n > 0 ? '$n' : '';
    Widget cell(String s) => Text(s, maxLines: 1, overflow: TextOverflow.ellipsis, style: muted);
    return _cells(
      thumb: Center(
        child: SizedBox(
          width: _thumb,
          height: height(context) - 10,
          child: ClipRRect(borderRadius: BorderRadius.circular(Radii.xs), child: cover),
        ),
      ),
      title: Row(children: [
        Flexible(child: TitleText(name, maxLines: 2, style: style?.copyWith(fontWeight: FontWeight.w600))),
        ListenableBuilder(
          listenable: app.shelf,
          builder: (context, _) => t.copies.any(app.shelf.contains)
              ? Padding(
                  padding: const EdgeInsetsDirectional.only(start: Gaps.min),
                  child: Tooltip(message: tr('In your library'), child: Icon(Icons.bookmark, size: 16, color: p.s.primary)))
              : const SizedBox(),
        ),
      ]),
      author: cell(_by(g).join(', ')),
      languages: _languagesOf(t, muted),
      chapters: cell(said),
      best: SourceName(g.source),
      sources: cell('${t.copies.length}'),
    );
  }
}
