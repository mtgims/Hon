import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/blacklist.dart';
import '../core/l10n.dart';
import '../core/library.dart' show LibraryItem;
import '../core/local_pages.dart';
import '../core/models.dart';
import '../core/summaries.dart' show TitleSummary;
import 'beside.dart';
import 'chapters.dart';
import 'detail_screen.dart' show TagChip;
import 'gallery_card.dart';
import 'linked_ui.dart';
import 'picked_title.dart' show AskingRest;
import 'shelf_ui.dart';
import 'title_page.dart' show CoverTheme;
import 'tokens.dart';
import 'widgets.dart';

/// A title picked in the library, Updates or History, for [Beside]: its cover, a button to read on, and its chapters, or its tags without any.
class PickedSeries extends StatefulWidget {
  const PickedSeries(this.g, {super.key, this.item, required this.where, required this.pick, this.summary, this.chapter, this.main, this.buttons});
  final Gallery g;
  final LibraryItem? item;

  /// Which filter setting applies, as for [Settings.verdict].
  final String where;
  final Pick pick;
  final TitleSummary? Function()? summary;

  /// The one its list starts at, when that's not the one to go on with.
  final Chapter? chapter;

  /// In place of the button to read on, and of those under it.
  final Widget Function(BuildContext context)? main;
  final List<(String, VoidCallback?)> Function(BuildContext context)? buttons;
  @override
  State<PickedSeries> createState() => _PickedSeriesState();
}

class _PickedSeriesState extends State<PickedSeries> with AskingRest {
  /// With its chapters, once they're here from hon.db.
  Gallery? _series;
  Object? _from;
  ScrollController? _scroll;

  Gallery get g => widget.g;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(PickedSeries old) {
    super.didUpdateWidget(old);
    unawaited(_load());
  }

  @override
  void dispose() {
    _scroll?.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final from = (widget.item, app.shelf.chaptersVersion(g.seriesKey));
    if (!g.isSeries) return;
    if (from != _from) {
      _from = from;
      var s = widget.item?.gallery ?? g;
      try {
        s = await app.shelf.withStoredChapters(s);
        await app.openSeries(g.seriesKey);
        // One read where it is may have been listed only now.
        s = await app.shelf.withStoredChapters(s);
      } on StateError {
        // hon.db can't be read, which the save banner says.
      }
      if (!mounted || _from != from) return;
      setState(() => _series = s);
    }
    // One outside the library: only its site has the list.
    if (widget.pick.asked && (_series?.chapters.isEmpty ?? false)) ask(g);
  }

  void _open() => openDetail(context, g, item: widget.item);

  @override
  Widget build(BuildContext context) => Watch(
        on: [app.summaries.part(g.seriesKey), app.shelf, app.settings],
        builder: (context, _) => _build(context),
      );

  Widget _build(BuildContext context) {
    final s = switch (_series) { final x? when x.chapters.isEmpty => full ?? x, final x => x };
    final verdict = app.settings.verdict(g, widget.where).action, blurred = verdict == BlAction.blur && !widget.pick.revealed.contains(g.key);
    final by = g.tagsIn('artist').isNotEmpty ? g.tagsIn('artist') : g.tagsIn('author');
    final sum = widget.summary?.call(), src = app.sources[g.source];
    final head = PickedHead(
      cover: GalleryCover(g, item: widget.item, width: PickedHead.coverWidth),
      name: displayTitle(g),
      blurred: blurred,
      by: by,
      facts: [
        if (g.isSeries && (sum?.total ?? 0) > 0) plural(sum!.total, '1 chapter', '{n} chapters')
        else if (g.isSeries && s != null && s.chapters.isNotEmpty) plural(s.chapters.length, '1 chapter', '{n} chapters')
        else if (!g.isSeries && g.pages > 0) plural(g.pages, '1 page', '{n} pages'),
        // One not started is all left, which is said above.
        if (sum != null && sum.done > 0) howFar(g, sum),
      ],
      onCover: blurred ? () => widget.pick.reveal(g.key) : _open,
      onMenu: (at) => showGalleryMenu(context, g, at: at, item: widget.item),
      main: ListenableBuilder(
        listenable: Listenable.merge([app.history, app.library, app.settings]),
        builder: (context, _) => widget.main?.call(context) ?? PickedHead.button(Icons.play_arrow_rounded, _readOn(s), canRead(g, widget.item) ? () => unawaited(openReader(context, g, item: widget.item)) : null),
      ),
      buttons: widget.buttons?.call(context) ?? [
        if (src != null && (widget.item == null || g.isSeries)) (tr('Download'), () => queueDownloads(context, [g])),
        if (app.shelf.contains(g)) (tr('Categories'), () => changeCategories(context, [g])),
        (tr('Details'), _open),
      ],
    );
    return PickedBody(
      head: head,
      list: ValueKey(s != null),
      controller: s == null ? null : (height) => _scroll ??= ScrollController(initialScrollOffset: _start(context, s, height)),
      rest: [
        if (widget.item?.linked ?? false) SliverToBoxAdapter(child: MissingNotice(g, padding: const EdgeInsets.fromLTRB(20, 8, 20, 8))),
        if (!g.isSeries)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
            sliver: SliverToBoxAdapter(
              child: blurred
                  ? null
                  : Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: [
                      for (final x in g.tags)
                        if (x.ns != 'language') TagChip(x, g.source),
                    ]),
            ),
          )
        else if (s != null && s.chapters.isEmpty && widget.pick.asked && app.sources.containsKey(g.source))
          ...about(context, g)
        else if (s != null)
          SliverPadding(padding: const EdgeInsets.fromLTRB(12, 4, 8, 0), sliver: ChapterList(s)),
      ],
    );
  }

  String _readOn(Gallery? s) {
    if (g.isSeries) return s == null ? tr(app.history.lastReadIn(g.seriesKey) == null ? 'Read' : 'Continue') : readLabel(s);
    final at = app.history.of(widget.item?.gallery ?? g)?.page ?? 0;
    return at == 0 ? tr('Read') : tr('Continue, page {page}', {'page': at + 1});
  }

  /// Down to [PickedSeries.chapter], or the one it goes on in, a third of the way into the list's
  /// [height].
  double _start(BuildContext context, Gallery s, double height) {
    final wanted = widget.chapter == null ? null : app.chapters.of(s).where((e) => e.chapter.id == widget.chapter!.id).firstOrNull;
    final to = wanted ?? switch (app.chapters.progress(s)) { (at: (:final entry, spot: _), started: true) => entry, _ => null };
    return to == null ? 0 : math.max(0, chapterOffset(context, s, to) - height / 3);
  }
}
/// [child] in the accent of [g]'s cover, when the user wants colours from covers.
class CoverAccent extends StatefulWidget {
  const CoverAccent(this.g, {super.key, this.item, required this.child});
  final Gallery g;
  final LibraryItem? item;
  final Widget child;
  @override
  State<CoverAccent> createState() => _CoverAccentState();
}

class _CoverAccentState extends State<CoverAccent> {
  LocalPage? _local;

  @override
  void initState() {
    super.initState();
    _find();
  }

  @override
  void didUpdateWidget(CoverAccent old) {
    super.didUpdateWidget(old);
    if (old.item != widget.item) _find();
  }

  void _find() {
    final it = widget.item;
    _local = it == null ? null : app.library.lastCover(it);
    if (it == null || _local != null) return;
    app.library.cover(it).then((c) {
      if (mounted && widget.item == it && c != null) setState(() => _local = c);
    }, onError: (Object _) {}); // the cover itself shows that it can't be read
  }

  @override
  Widget build(BuildContext context) {
    final g = widget.g, item = widget.item;
    final ImageProvider? art = _local != null ? pageImage(_local!) : item == null && g.thumb.isNotEmpty ? AppImage.url(g.thumb, source: g.source) : null;
    return CoverTheme(colors: (coverKey(g, item), art), child: widget.child);
  }
}
