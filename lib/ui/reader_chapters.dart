import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/l10n.dart';
import '../core/library.dart' show LibraryItem;
import '../core/models.dart';
import 'chapter_browse.dart';
import 'chapters.dart';
import 'feed.dart' show checkSourceOf, openCheckButton;
import 'gallery_card.dart' show GalleryCover, displayTitle;
import 'kit/kit.dart';
import 'picked_series.dart' show CoverAccent;
import 'tokens.dart';
import 'widgets.dart' show Watch;

/// At the page's left on a desktop: the series being read, its chapters from [chapter] on, and a
/// click to read another. Over the page, or beside it when kept open.
class ReaderChapters extends StatelessWidget {
  const ReaderChapters(this.chapter, {super.key, required this.onRead, required this.onKeep, this.onShown, this.bar});

  /// The one being read.
  final Gallery chapter;

  /// Done once the chapter shows; what it throws is said here.
  final Future<void> Function(Gallery series, ChapterEntry e, Spot? at) onRead;

  /// The chapter picked last shows.
  final VoidCallback? onShown;

  /// Beside the page from now on, or over it again.
  final VoidCallback onKeep;

  /// Beside the page: the start of the reader's top bar, which stays where it was.
  final Widget? bar;

  static const width = 300.0;

  static bool fits(BuildContext context) => isDesktop(context) && MediaQuery.sizeOf(context).width >= 800;

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), kept = bar != null;
    final keep = IconButton(
      tooltip: tr('Keep the chapter list open'),
      isSelected: kept,
      icon: const Icon(Icons.push_pin_outlined, size: 20),
      selectedIcon: const Icon(Icons.push_pin, size: 20),
      onPressed: onKeep,
    );
    return Container(
      width: width,
      decoration: BoxDecoration(color: p.page, border: BorderDirectional(end: BorderSide(color: p.border))),
      child: Material(
        type: MaterialType.transparency,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          ?bar,
          Expanded(child: ReaderChapterList(chapter, onRead: onRead, onShown: onShown, action: keep)),
        ]),
      ),
    );
  }
}

/// The series being read and its chapters, to read another: beside the page, or in a panel over it.
class ReaderChapterList extends StatefulWidget {
  const ReaderChapterList(this.chapter, {super.key, required this.onRead, this.onShown, this.action, this.scroll});

  /// The one being read.
  final Gallery chapter;

  /// Done once the chapter shows; what it throws is said here.
  final Future<void> Function(Gallery series, ChapterEntry e, Spot? at) onRead;

  /// The chapter picked last shows.
  final VoidCallback? onShown;

  /// After the series' name.
  final Widget? action;

  /// The sheet's it is in.
  final ScrollController? scroll;

  @override
  State<ReaderChapterList> createState() => _ReaderChapterListState();
}

class _ReaderChapterListState extends State<ReaderChapterList> {
  Gallery? _series;
  ScrollController? _own;
  ScrollController? get _scroll => widget.scroll ?? _own;

  /// A sheet's list starts at its top: it shows once it is where it opens.
  bool _placed = false;

  /// The chapter clicked, until it shows or can't.
  (ChapterEntry, Spot?)? _opening;
  Object? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(ReaderChapterList old) {
    super.didUpdateWidget(old);
    if (old.chapter.seriesKey != widget.chapter.seriesKey) {
      _series = null;
      _own?.dispose();
      _own = null;
      _placed = false;
      unawaited(_load());
    } else if (old.chapter.key != widget.chapter.key) {
      if (_error != null) _error = _opening = null;
      WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? _follow() : null);
    }
  }

  @override
  void dispose() {
    _own?.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final of = widget.chapter;
    final s = await app.readingOn.seriesOf(of) ?? of.series;
    await app.openSeries(of.seriesKey);
    if (mounted && widget.chapter.seriesKey == of.seriesKey) setState(() => _series = s);
  }

  double? _rowAt(BuildContext context, Gallery s) {
    final e = app.chapters.of(s).where((e) => e.gallery.key == widget.chapter.key).firstOrNull;
    return e == null ? null : chapterOffset(context, s, e);
  }

  /// At the top when the row [at] shows there.
  static double _opensAt(double at, double high) => at + 60 <= high ? 0 : at - high / 3;

  void _place(double to) => WidgetsBinding.instance.addPostFrameCallback((_) {
        final c = widget.scroll;
        if (!mounted || _placed || c == null || !c.hasClients) return;
        c.jumpTo(math.min(to, c.position.maxScrollExtent));
        setState(() => _placed = true);
      });

  /// Read on into another chapter: its row comes into view, when it isn't.
  void _follow() {
    final s = _series, c = _scroll;
    if (s == null || c == null || !c.hasClients) return;
    final at = _rowAt(context, s), p = c.position;
    if (at == null || at >= p.pixels && at + 60 <= p.pixels + p.viewportDimension) return;
    final to = (at - p.viewportDimension / 3).clamp(0.0, p.maxScrollExtent);
    unawaited(Motion.scroll(c, to));
  }

  Future<void> _read(Gallery s, ChapterEntry e, Spot? at) async {
    final mine = (e, at);
    setState(() {
      _opening = mine;
      _error = null;
    });
    Object? error;
    try {
      await widget.onRead(s, e, at);
    } catch (err) {
      error = err;
    }
    if (!mounted || !identical(_opening, mine)) return;
    setState(() {
      _error = error;
      if (error == null) _opening = null;
    });
    if (error == null) widget.onShown?.call();
  }

  @override
  Widget build(BuildContext context) {
    final s = _series, p = Palette(context), text = Theme.of(context).textTheme;
    final LibraryItem? item = app.library.byKey[widget.chapter.seriesKey] ?? app.library.seriesHolding(widget.chapter.key);
    return s == null
        ? const Center(child: Spinner())
        : CoverAccent(
            s,
            item: item,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Padding(
                padding: EdgeInsets.fromLTRB(16, widget.scroll == null ? 16 : 0, 16, 12),
                child: Row(children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(Radii.sm),
                    child: SizedBox(width: 56, height: 80, child: GalleryCover(s, item: item, width: 56)),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Watch(
                      on: [app.settings.part('grid.titleLang')],
                      builder: (context, _) => TitleText(displayTitle(s), maxLines: 3, style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                    ),
                  ),
                  ?widget.action,
                ]),
              ),
              if (_error case final e?)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('$e', maxLines: 4, overflow: TextOverflow.ellipsis, style: TextStyle(color: p.s.error)),
                    const SizedBox(height: Gaps.min),
                    if (_opening case (final entry, final at)?)
                      if (checkSourceOf(e) case final id?)
                        openCheckButton(id, () => unawaited(_read(s, entry, at)))
                      else
                        FilledButton.tonal(onPressed: () => unawaited(_read(s, entry, at)), child: Text(tr('Retry'))),
                  ]),
                ),
              SizedBox(height: 2, child: _opening != null && _error == null ? const ProgressBar(height: 2) : null),
              Expanded(
                child: PlainRows(
                  short: true,
                  child: TopFade(
                    child: LayoutBuilder(
                      builder: (context, box) {
                        double opens() => _opensAt(_rowAt(context, s) ?? 0, box.maxHeight);
                        final sheet = widget.scroll != null;
                        if (sheet && !_placed) _place(opens());
                        return Opacity(
                          opacity: sheet && !_placed ? 0 : 1,
                          child: ChapterBrowse(room: 8, child: CustomScrollView(
                            controller: widget.scroll ?? (_own ??= ScrollController(initialScrollOffset: opens())),
                            primary: false,
                            slivers: [
                              SliverPadding(
                                padding: const EdgeInsets.fromLTRB(12, 4, 8, 0),
                                sliver: ChapterList(s, now: widget.chapter.key, onRead: (e, at) => unawaited(_read(s, e, at))),
                              ),
                            ],
                          )),
                        );
                      },
                    ),
                  ),
                ),
              ),
            ]),
          );
  }
}
