import 'dart:async';

import 'dart:math';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/app.dart';
import '../core/blacklist.dart';
import '../core/downloads.dart';
import '../core/library.dart';
import '../core/models.dart';
import '../core/telemetry.dart';
import '../core/l10n.dart';
import '../core/work.dart';
import '../sources/source.dart';
import 'chapters.dart';
import 'kit/kit.dart';
import 'gallery_card.dart';
import 'search_screen.dart';
import 'shelf_ui.dart';
import 'tokens.dart';
import 'widgets.dart';
import 'navigation.dart';

class DetailScreen extends StatefulWidget {
  final Gallery gallery;
  final LibraryItem? item;
  const DetailScreen(this.gallery, {super.key, this.item});
  @override
  State<DetailScreen> createState() => _DetailScreenState();
}

class _DetailScreenState extends State<DetailScreen> {
  /// Height of the floating buttons without the room below them, which changes as the shell's bar
  /// folds. The list's end room uses this so it keeps its length.
  /// Starts from the last page's, so the page isn't built twice on open just to learn it again.
  static double _lastBarHeight = 0;
  double _barHeight = _lastBarHeight;
  late Gallery g = widget.gallery;
  late LibraryItem? _given = widget.item;
  String? error;
  String? errorCode;
  bool loading = false;
  bool? favorite;
  final _scroll = ScrollController();
  final _sel = Selection();

  /// The series page asked of the site, given up when this page closes (unless Read still wants it).
  final _stop = Stop();

  Source? get src => app.sources[g.source];
  LibraryItem? get item => app.library.byKey[g.key] ?? _given;

  @override
  void initState() {
    super.initState();
    nav.refreshSignal.addListener(_onRefresh);
    // What was read in it comes from hon.db beside the chapter list, not after it.
    unawaited(app.history.loadSeries(widget.gallery.seriesKey));
    // Saved galleries open offline from their own metadata.
    if (item != null) {
      g = item!.gallery;
      // Saved series still ask the source for new chapters.
      if (g.isSeries) _load();
    } else {
      // A library card's series: its chapters as last listed, until the site answers.
      if (g.isSeries && g.chapters.isEmpty && app.shelf.contains(g)) {
        unawaited(app.shelf.withStoredChapters(g).then((s) {
          if (mounted && g.chapters.isEmpty && s.chapters.isNotEmpty) setState(() => g = s);
        }));
      }
      _load();
    }
  }

  @override
  void dispose() {
    _stop.stop();
    nav.refreshSignal.removeListener(_onRefresh);
    _scroll.dispose();
    _sel.dispose();
    super.dispose();
  }

  void _onRefresh() {
    if (TickerMode.valuesOf(context).enabled && (ModalRoute.of(context)?.isCurrent ?? true)) _load();
  }

  /// Series saved before covers were kept get one when opened.
  Future<void> _saveArt(Gallery d) async {
    final it = item;
    if (it == null || !it.isSeries || it.art != null || d.thumb.isEmpty || !app.settings.b('dl.seriesCover')) return;
    try {
      final bytes = await app.images.get(d.thumb, (_) async => Uri.parse(d.thumb), source: d.source);
      if (!app.library.items.contains(it)) return; // deleted meanwhile
      if (await app.library.saveArt(it.path, bytes, d.thumb)) await app.library.scan();
    } on Exception {
      // Page 1 stays the cover.
    }
  }

  Future<void> _load() async {
    if (src == null) return;
    setState(() {
      loading = true;
      error = errorCode = null;
    });
    try {
      // Shared with Read pressed meanwhile: the site is asked once.
      final d = await app.series.get(src!, g, stop: _stop, onPart: (first) {
        if (mounted) setState(() => g = first);
      });
      if (!mounted) return;
      setState(() {
        g = d;
        loading = false;
        favorite = src!.isFavorite(g);
      });
      _saveArt(d);
    } catch (e) {
      if (mounted) {
        setState(() {
          loading = false;
          error = '$e';
          errorCode = e is SourceException ? e.code : null;
        });
      }
    }
  }

  Future<void> _read({int? page}) async {
    await (g.isSeries ? continueSeries(context, g) : openReader(context, g, item: item, page: page));
    if (mounted) setState(() {});
  }

  /// "Continue: Chapter 4" for a series, the page number otherwise.
  String _readLabel(int progress, {bool short = false}) {
    if (g.isSeries) {
      final (:at, :started) = app.chapters.progress(g);
      if (at == null) return tr('Read');
      return '${started ? tr('Continue') : tr('Read')}: ${at.entry.chapter.label}';
    }
    if (progress == 0) return tr('Read');
    return short ? tr('Continue, page {page}', {'page': progress + 1}) : tr('Continue from page {page}', {'page': progress + 1});
  }

  String get _downloadLabel {
    if (!g.isSeries) return tr('Download');
    final n = app.chapters.missing(g), all = n == app.chapters.of(g).length;
    return item == null && all ? tr('Download all chapters') : item == null ? plural(n, 'Download 1 chapter', 'Download {n} chapters') : plural(n, 'Download 1 new chapter', 'Download {n} new chapters');
  }

  bool get _allThere => g.isSeries && app.chapters.missing(g) == 0;

  Future<void> _favorite() async {
    try {
      final on = !(favorite ?? false);
      final folder = on ? await pickFavoriteFolder(context, src!) : '';
      if (folder == null) return;
      final v = await src!.setFavorite(g, on, folder: folder);
      if (mounted) setState(() => favorite = v);
    } catch (e) {
      if (mounted) toast(context, '$e');
    }
  }

  Future<void> _libraryMenu(BuildContext anchor) =>
      showActions(anchor, [MenuAct.header(displayTitle(g)), ...libraryActions(anchor, g)]);

  Future<void> _delete() async {
    final it = item!;
    await deleteItem(context, it);
    if (!mounted || app.library.items.contains(it)) return;
    _given = null;
    Navigator.of(context).maybePop();
  }

  Widget _download() => ListenableBuilder(
        listenable: Listenable.merge([app.downloads, app.downloads.part(g.key), app.library]),
        builder: (context, _) {
          if (item != null && !(g.isSeries && src != null && !_allThere)) {
            return OutlinedButton.icon(
                icon: Icon(Icons.delete_outline, size: 18, color: Palette(context).s.error), label: Text(tr('Delete from disk')), onPressed: _delete);
          }
          if (src == null) return const SizedBox();
          final t = app.downloads.taskFor(g);
          if (t == null && _allThere) return const SizedBox();
          if (t != null && t.status != DlStatus.failed && t.status != DlStatus.done) {
            return OutlinedButton.icon(
              icon: const Spinner(size: 16),
              label: Text(t.status == DlStatus.running ? tr('Cancel ({done}/{pages})', {'done': t.done, 'pages': t.gallery.pages}) : tr('Cancel ({status})', {'status': tr(t.status.name, const {}, 'status')})),
              onPressed: () => app.downloads.remove(t),
            );
          }
          return OutlinedButton.icon(
            icon: const Icon(Icons.download, size: 18),
            label: Text(t?.status == DlStatus.failed ? tr('Retry download') : _downloadLabel),
            onPressed: () => queueDownloads(context, [g]),
          );
        },
      );

  /// The selection bar sits over the scrolling part.
  Widget _selecting(Widget child) =>
      g.isSeries ? SelectionScope(selection: _sel, actions: (c) => chapterActions(c, g, _sel), child: child) : child;

  Widget _info(BuildContext context, String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 110, child: Text(k, style: TextStyle(color: Palette(context).muted))),
          Expanded(child: SelectableText(v)),
        ]),
      );

  Widget _touch(BuildContext context, _Content info, Widget coverImg, int progress) {
    final p = Palette(context), text = Theme.of(context).textTheme, s = app.settings;
    final ios = iosStyle(context);
    final it = item, style = s.s('detail.cover'), readable = canRead(g, it);
    final cover = Semantics(
      button: true,
      label: tr('Read'),
      child: GestureDetector(onTap: readable ? _read : null, child: coverImg),
    );
    final facts = [
      [src?.name ?? tr('Local'), if (g.source != 'local') '#${g.shortId}'].join(' '),
      if (g.isSeries && g.chapters.isNotEmpty) plural(g.chapters.length, '1 chapter', '{n} chapters') else if (g.pages > 0) plural(g.pages, '1 page', '{n} pages'),
      if (g.language.isNotEmpty) g.language,
      if (g.category.isNotEmpty) g.category,
      if (g.rating > 0) '★ ${g.rating.toStringAsFixed(1)}',
      if (g.favorites > 0) '♡ ${g.favorites}',
    ];
    Widget titles({bool large = false}) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SelectableText(displayTitle(g),
              style: (large ? text.titleLarge : text.titleMedium)?.copyWith(fontWeight: FontWeight.w700, height: 1.3)),
          if (g.titleAlt.isNotEmpty && g.titleAlt != displayTitle(g))
            Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(g.titleAlt,
                    maxLines: 3, overflow: TextOverflow.ellipsis, style: (large ? text.bodyMedium : text.bodySmall)?.copyWith(color: p.muted))),
          SizedBox(height: large ? 14 : 10),
          // iOS: one grey line, as Apple Books; boxes otherwise.
          if (ios)
            Text(facts.join('  ·  '), style: text.bodyMedium?.copyWith(color: p.muted))
          else
            Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: [
              for (final f in facts)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(color: p.s.surfaceContainerHigh, borderRadius: BorderRadius.circular(Radii.sm)),
                  child: Text(f, style: text.labelMedium),
                ),
            ]),
        ]);
    // Stacked: Read on its own row, the rest labelled below. Floating: over the list, so the
    // iOS style's glass blurs what passes under it.
    Widget bar({bool stacked = false, bool floating = false}) => ListenableBuilder(
          listenable: Listenable.merge([app.downloads, app.downloads.part(g.key), app.library, app.shelf]),
          builder: (context, _) {
            final it = item, t = app.downloads.taskFor(g);
            final busy = t != null && t.status != DlStatus.failed && t.status != DlStatus.done;
            final total = t?.gallery.pages ?? 0;
            final read = FilledButton.icon(
              style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(Glass.toolbar),
                  shape: ios ? const StadiumBorder() : RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.lg))),
              icon: const Icon(Icons.menu_book, size: 20),
              label: ReadLabel(_readLabel(progress, short: true)),
              onPressed: readable ? _read : null,
            );
            final more = [
              if (it != null && g.isSeries && src != null && !busy && !_allThere)
                _BarButton(const Icon(Icons.download), _downloadLabel, () => queueDownloads(context, [g]), short: stacked ? tr('New', const {}, 'chapters') : null),
              if (it != null)
                Builder(
                    builder: (c) => _BarButton(Icon(Icons.download_done, color: p.s.primary), tr('Saved'), () => showActions(c, [
                          MenuAct.header(tr('Saved on this device')),
                          MenuAct(tr('Delete from disk…'), _delete, icon: Icons.delete_outline, danger: true),
                        ]), short: stacked ? tr('Saved') : null))
              else if (src != null && (busy || !_allThere))
                busy
                    ? _BarButton(
                        Stack(alignment: Alignment.center, children: [
                          SizedBox(width: 30, height: 30, child: CircularProgressIndicator(strokeWidth: 3, value: t.done == 0 || total == 0 ? null : t.done / total)),
                          const Icon(Icons.close, size: 16),
                        ]),
                        tr('Cancel download ({done} of {n})', {'done': t.done, 'n': total}),
                        () => app.downloads.remove(t),
                        short: stacked ? tr('Cancel') : null)
                    : _BarButton(Icon(t?.status == DlStatus.failed ? Icons.replay : Icons.download),
                        t?.status == DlStatus.failed ? tr('Retry download') : _downloadLabel, () => queueDownloads(context, [g]),
                        short: stacked ? (t?.status == DlStatus.failed ? tr('Retry') : tr('Download')) : null),
              Builder(builder: (c) {
                final kept = app.shelf.contains(g);
                return _BarButton(Icon(kept ? Icons.bookmark : Icons.bookmark_border, color: kept ? p.s.primary : null),
                    kept ? tr('In library') : tr('Add to library'), () => kept ? _libraryMenu(c) : addToLibrary(context, [g]),
                    short: stacked ? (kept ? tr('In library') : tr('Library')) : null);
              }),
              if (src?.canEditFavorites ?? false)
                _BarButton(Icon(favorite == true ? Icons.favorite : Icons.favorite_border, color: favorite == true ? p.s.primary : null),
                    favorite == true ? tr('Remove favorite') : tr('Add to favorites'), _favorite,
                    short: stacked ? (favorite == true ? tr('Favorited') : tr('Favorite')) : null),
            ];
            Widget column() => Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  read,
                  if (more.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Row(children: [
                      for (final (i, b) in more.indexed) ...[if (i > 0) const SizedBox(width: 8), Expanded(child: b)],
                    ]),
                  ],
                ]);
            if (stacked) return column();
            if (ios) {
              // Apple's toolbar: the accent capsule, then the other buttons in one glass capsule.
              final group = more.isEmpty ? null : GlassGroup(more, size: Glass.toolbar, blur: floating);
              return LayoutBuilder(
                  builder: (_, box) => group != null && box.maxWidth - more.length * Glass.toolbar < 160
                      ? Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [read, const SizedBox(height: 8), Center(child: group)])
                      : Row(children: [Expanded(child: read), if (group != null) ...[const SizedBox(width: 8), group]]));
            }
            // On a narrow screen (small phone, large App size) Read gets a row of its own.
            return LayoutBuilder(
                builder: (_, box) => box.maxWidth - more.length * 60 < 160
                    ? column()
                    : Row(children: [
                        Expanded(child: read),
                        for (final b in more) ...[const SizedBox(width: 8), b],
                      ]));
          },
        );
    final resume = progress > 0 && g.pages > 0 && !g.isSeries
        ? Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(children: [
              Expanded(
                child: ClipRRect(
                    borderRadius: BorderRadius.circular(Radii.xs), child: LinearProgressIndicator(value: (progress + 1) / g.pages, minHeight: 5)),
              ),
              const SizedBox(width: 12),
              Text('${progress + 1} / ${g.pages}', style: text.labelMedium?.copyWith(color: p.muted)),
              TextButton(onPressed: () => _read(page: 0), child: Text(tr('Start over'))),
            ]),
          )
        : null;
    final appBar = AppBar(
      leading: hasPageBelow(context) ? glassBack(context) : null,
      leadingWidth: ios ? Glass.leadingWidth : null,
      toolbarHeight: ios ? Glass.bar + 4 : null,
      centerTitle: ios ? true : null,
      // The title is in the page already; show it here once it scrolled away.
      title: ListenableBuilder(
        listenable: _scroll,
        builder: (_, _) => AnimatedOpacity(
          duration: Motion.of(Motion.fast),
          // Rotating between layouts briefly attaches two scroll views.
          opacity: _scroll.positions.any((p) => p.hasPixels && p.pixels > 90) ? 1 : 0,
          child: Text(displayTitle(g), maxLines: 1, overflow: TextOverflow.ellipsis, style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
        ),
      ),
      actions: [
        barActions(context, [
          if (src != null)
            IconButton(tooltip: tr('Copy link'), icon: const Icon(Icons.link), onPressed: () {
              Clipboard.setData(ClipboardData(text: '${src!.webUrl(g)}'));
              toast(context, tr('Link copied'));
            }),
          Builder(builder: (c) => IconButton(tooltip: tr('More'), icon: Icon(moreIcon(context)), onPressed: () => showGalleryMenu(c, g, item: it))),
        ]),
        SizedBox(width: ios ? Glass.margin : 4),
      ],
    );
    Widget scroller(List<Widget> head, EdgeInsets padding, {required double maxWidth, bool center = true, bool floating = false}) => RefreshIndicator(
          onRefresh: _load,
          child: info(head,
              padding: padding, maxWidth: maxWidth, center: center, floating: floating, controller: _scroll, physics: const AlwaysScrollableScrollPhysics()),
        );

    return WidthBuilder(builder: (context, width) {
      // Tablets: cover and buttons stay put on the left while the details scroll.
      if (style != 'none' && touchColumns(context, width)) {
        final side = (width * .34).clamp(250.0, 380.0);
        // The cover takes 58% of the height below the app bar.
        final above = appBar.preferredSize.height + MediaQuery.paddingOf(context).top;
        return Scaffold(
          appBar: appBar,
          body: SafeArea(
            top: false,
            child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              SizedBox(
                width: side,
                child: LayoutBuilder(
                  builder: (context, column) => SingleChildScrollView(
                    padding: withBarRoom(context, const EdgeInsets.fromLTRB(20, 4, 8, 20)),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      Center(child: ConstrainedBox(constraints: BoxConstraints(maxHeight: (column.maxHeight + above) * .58), child: cover)),
                      const SizedBox(height: 16),
                      ?resume,
                      bar(stacked: true),
                    ]),
                  ),
                ),
              ),
              Expanded(
                child: _selecting(scroller([titles(large: true), const SizedBox(height: 20)], const EdgeInsets.fromLTRB(16, 4, 20, 20),
                    maxWidth: 820)),
              ),
            ]),
          ),
        );
      }
      final below = s.b('detail.bar');
      return Scaffold(
        appBar: appBar,
        // The buttons float over the page; a strip behind them cut the chapter list off.
        extendBody: below,
        bottomNavigationBar: !below
            ? null
            : Material(
                type: MaterialType.transparency,
                // Clear of the gesture pill even while the shell's bar is folded.
                child: UncoveredBottom(
                  child: SafeArea(
                    top: false,
                    child: Center(
                      heightFactor: 1,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 792),
                        child: Measured((h) {
                          if (h != _barHeight) WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? setState(() => _barHeight = _lastBarHeight = h) : null);
                        }, Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 8), child: bar(floating: true))),
                      ),
                    ),
                  ),
                ),
              ),
        body: _selecting(scroller(
          [
                if (style == 'side')
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    SizedBox(width: 124, child: ConstrainedBox(constraints: const BoxConstraints(maxHeight: 200), child: cover)),
                    const SizedBox(width: 14),
                    Expanded(child: titles()),
                  ])
                else ...[
                  if (style == 'large') ...[
                    Center(child: ConstrainedBox(constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .48), child: cover)),
                    const SizedBox(height: 16),
                  ],
                  titles(),
                ],
                const SizedBox(height: 16),
                ?resume,
                if (!below) ...[bar(), const SizedBox(height: 16)],
          ],
          const EdgeInsets.fromLTRB(16, 4, 16, 16),
          maxWidth: 760,
          floating: below,
        )),
      );
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: Listenable.merge([app.settings, app.library, app.history]), builder: (context, _) => Telemetry.time('detail.build', () => _build(context), () => {'n': g.chapters.length}));

  Widget _build(BuildContext context) {
    final p = Palette(context), text = Theme.of(context).textTheme;
    final desk = isDesktop(context);
    final progress = app.history.of(g)?.page ?? 0;
    final it = item;
    // A placeholder of a usual cover's shape until it loads, so nothing around it jumps.
    Widget coverSpace(BoxConstraints box, {bool remote = true}) {
      final w = box.maxWidth.isFinite ? box.maxWidth : 200.0, h = w * 1.42;
      // The card's smaller cover, already loaded, shows until the full one arrives.
      final small = widget.gallery.thumb;
      return Container(
          width: w,
          height: box.maxHeight.isFinite ? min(h, box.maxHeight) : h,
          color: p.raised,
          child: !remote || small.isEmpty || small == g.thumb ? null : Image(image: AppImage.url(small, source: g.source), fit: BoxFit.cover, gaplessPlayback: true));
    }

    Widget sized(ImageProvider i, {bool remote = true}) => LayoutBuilder(builder: (context, box) {
          final w = box.maxWidth.isFinite ? box.maxWidth : 400.0;
          return Image(
              image: BoxImage.of(context, i, Size(w, box.maxHeight.isFinite ? box.maxHeight : w * 2), BoxFit.contain),
              fit: BoxFit.contain,
              filterQuality: FilterQuality.medium,
              frameBuilder: (_, child, frame, sync) => frame != null || sync ? child : coverSpace(box, remote: remote),
              errorBuilder: (_, _, _) => const SizedBox(height: 200));
        });
    final coverImg = ClipRRect(
      borderRadius: BorderRadius.circular(app.settings.d('grid.radius')),
      child: it != null
          ? FutureBuilder<LocalPage?>(
              future: app.library.cover(it),
              builder: (_, f) => f.data == null ? LayoutBuilder(builder: (_, box) => coverSpace(box, remote: false)) : sized(pageImage(f.data!), remote: false))
          : g.thumb.isEmpty
              ? Container(height: 200, color: p.raised, child: const Center(child: Icon(Icons.image_outlined)))
              : sized(AppImage.url(g.thumb, source: g.source)),
    );
    final buttons = <Widget>[
      FilledButton.icon(
        icon: const Icon(Icons.menu_book, size: 18),
        label: ReadLabel(_readLabel(progress)),
        onPressed: !canRead(g, it) ? null : _read,
      ),
      if (progress > 0 && !g.isSeries) OutlinedButton.icon(icon: const Icon(Icons.first_page, size: 18), label: Text(tr('Read from the start')), onPressed: () => _read(page: 0)),
      _download(),
      ListenableBuilder(
        listenable: app.shelf,
        builder: (c, _) {
          final kept = app.shelf.contains(g);
          return OutlinedButton.icon(
            icon: Icon(kept ? Icons.bookmark : Icons.bookmark_border, size: 18),
            label: Text(kept ? tr('In library') : tr('Add to library')),
            onPressed: () => kept ? _libraryMenu(c) : addToLibrary(context, [g]),
          );
        },
      ),
      if (src?.canEditFavorites ?? false)
        OutlinedButton.icon(
          icon: Icon(favorite == true ? Icons.favorite : Icons.favorite_border, size: 18),
          label: Text(favorite == true ? tr('Remove favorite') : tr('Add to favorites')),
          onPressed: _favorite,
        ),
    ];

    final groups = <String, List<Tag>>{};
    const order = ['artist', 'group', 'parody', 'character', 'language', 'category', 'female', 'male', 'mixed', 'other', 'tag'];
    final sorted = [...g.tags]..sort((a, b) {
        int i(String n) => order.contains(n) ? order.indexOf(n) : 99;
        return i(a.ns).compareTo(i(b.ns));
      });
    for (final t in sorted) {
      groups.putIfAbsent(t.ns, () => []).add(t);
    }
    final labels = {'artist': tr('Artist'), 'group': tr('Circle'), 'parody': tr('Parody'), 'character': tr('Characters'), 'language': tr('Language'), 'category': tr('Category'), 'female': tr('Female'), 'male': tr('Male'), 'mixed': tr('Mixed'), 'other': tr('Other'), 'tag': tr('Tags')};

    // A repaint boundary per chip: hundreds of tags repainted every frame made long series lag,
    // and one layer for all of them was too big for the phone and stayed blank.
    Widget chips(List<Tag> l) =>
        Wrap(spacing: desk ? 6 : 0, runSpacing: desk ? 6 : 0, children: [for (final t in l) RepaintBoundary(child: TagChip(t, g.source))]);
    final above = !desk && app.settings.s('detail.tagLabels') == 'above';
    final infoTop = <Widget>[
      if (desk) SelectableText(displayTitle(g), style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w700, height: 1.25)),
      if (desk && g.titleAlt.isNotEmpty && g.titleAlt != displayTitle(g))
        Padding(padding: const EdgeInsets.only(top: 6), child: SelectableText(g.titleAlt, style: text.titleSmall?.copyWith(color: p.muted))),
      if (desk) const SizedBox(height: 20),
      if (loading) const Padding(padding: EdgeInsets.only(bottom: 16), child: LinearProgressIndicator()),
      if (error != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Row(children: [
            Icon(Icons.error_outline, color: p.s.error, size: 20),
            const SizedBox(width: 10),
            Expanded(child: SelectableText(error!, style: TextStyle(color: p.s.error))),
            if (errorCode == 'notFound')
              for (final o in elsewhere(g, app.sources))
                TextButton(onPressed: () => openDetail(context, galleryOn(g, o)), child: Text(tr('Open in {site}', {'site': o.name}))),
            if (errorCode == 'browserCheck')
              TextButton(
                  onPressed: () {
                    app.extensions.showNextCheck(g.source);
                    _load();
                  },
                  child: Text(tr('Open the check'))),
            TextButton(onPressed: _load, child: Text(tr('Retry'))),
          ]),
        ),
      if (g.description.isNotEmpty) Section(title: tr('About'), children: [_About(g.description)]),
    ];
    final help = app.settings.s('detail.tagTap') == 'menu'
        ? null
        : desk ? tr('Click to search. Right-click to filter.') : tr('Tap to search. Long-press for more, including your filters.');
    // Built row by row: tags sit below the chapters, and building hundreds of chips up front
    // dropped frames on open.
    final infoBottom = <Widget>[
      if (groups.isNotEmpty) ...[
        Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 8), child: Text(tr('Tags'), style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700))),
        if (help != null) Padding(padding: const EdgeInsets.fromLTRB(4, 0, 4, 8), child: Text(help, style: text.bodySmall?.copyWith(color: p.muted))),
        for (final (i, e) in groups.entries.indexed)
          SectionRow(
            first: i == 0,
            last: i == groups.length - 1,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: above
                  ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(labels[e.key] ?? e.key, style: text.labelMedium?.copyWith(color: p.muted)),
                      const SizedBox(height: 7),
                      chips(e.value),
                    ])
                  : Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      SizedBox(
                          width: desk ? 110 : 84,
                          child: Padding(padding: const EdgeInsets.only(top: 5), child: Text(labels[e.key] ?? e.key, style: TextStyle(color: p.muted)))),
                      Expanded(child: chips(e.value)),
                    ]),
            ),
          ),
        const SizedBox(height: 24),
      ],
      Section(title: tr('Information'), children: [
        _info(context, tr('Source'), [src?.name ?? tr('Local'), if (g.source != 'local') '#${g.shortId}'].join('  ')),
        if (g.pages > 0 && !g.isSeries) _info(context, tr('Pages'), '${g.pages}'),
        if (g.category.isNotEmpty) _info(context, tr('Category'), g.category),
        if (g.rating > 0) _info(context, tr('Rating'), '${g.rating}'),
        if (g.favorites > 0) _info(context, tr('Favorites'), '${g.favorites}'),
        if (g.uploader.isNotEmpty) _info(context, tr('Uploader'), g.uploader),
        if (g.posted != null && g.posted!.year > 2000) _info(context, tr('Posted'), g.posted!.toIso8601String().substring(0, 10)),
        if (it != null) _info(context, tr('Saved in'), it.path),
      ]),
    ];

    // Slivers, so chapters are only built as they scroll into view.
    Widget info(List<Widget> head, {required EdgeInsets padding, double maxWidth = double.infinity, bool center = true,
            bool floating = false, ScrollController? controller, ScrollPhysics? physics}) =>
        WidthBuilder(builder: (context, width) {
          final spare = width.isFinite ? max(0.0, width - padding.horizontal - maxWidth) : 0.0;
          // Room to scroll the end out from under the floating buttons and the bar. Fixed rather than
          // following the fold, which would lay a long list out again every frame.
          final room = max(BarRoom.of(context), MediaQueryData.fromView(View.of(context)).viewPadding.bottom / uiScale);
          final under = floating ? _barHeight + room : BarRoom.of(context);
          return CustomScrollView(controller: controller, physics: physics, slivers: [
            SliverPadding(
              padding: padding.copyWith(
                  left: padding.left + (center ? spare / 2 : 0), right: padding.right + (center ? spare / 2 : spare), bottom: padding.bottom + under),
              sliver: SliverMainAxisGroup(slivers: [
                SliverToBoxAdapter(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [...head, ...infoTop])),
                if (g.isSeries) _NextFrame(ChapterList(g, selection: _sel)),
                SliverList.list(children: infoBottom),
              ]),
            ),
          ]);
        });

    if (!desk) return _touch(context, info, coverImg, progress);
    return Pane(
      title: displayTitle(g),
      actions: [
        if (src != null) ...[
          BarAction(Icons.link, tr('Copy link'), () {
            Clipboard.setData(ClipboardData(text: '${src!.webUrl(g)}'));
            toast(context, tr('Link copied'));
          }, iconOnly: true),
          BarAction(Icons.open_in_browser, tr('Open in browser'), () => launchUrl(src!.webUrl(g), mode: LaunchMode.externalApplication), iconOnly: true),
        ],
        Builder(builder: (c) => IconButton(tooltip: tr('More'), icon: const Icon(Icons.more_horiz, size: 20), onPressed: () => showGalleryMenu(c, g, item: it))),
      ],
      body: ListenableBuilder(
        listenable: Listenable.merge([app.library, app.settings]),
        builder: (context, _) => LayoutBuilder(
          builder: (c, box) => desk && box.maxWidth > 680
              ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  // Cover and actions stay put while the details scroll.
                  Container(
                    width: (box.maxWidth * .3).clamp(230, 340),
                    height: double.infinity,
                    decoration: BoxDecoration(border: Border(right: BorderSide(color: p.border))),
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(24),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: Semantics(button: true, label: tr('Read'), child: GestureDetector(onTap: !canRead(g, it) ? null : _read, child: coverImg)),
                        ),
                        const SizedBox(height: 16),
                        for (final b in buttons) Padding(padding: const EdgeInsets.only(bottom: 8), child: b),
                      ]),
                    ),
                  ),
                  Expanded(child: _selecting(info(const [], padding: const EdgeInsets.all(28), maxWidth: 860, center: false))),
                ])
              : _selecting(info([
                  Center(child: ConstrainedBox(constraints: const BoxConstraints(maxHeight: 340), child: coverImg)),
                  const SizedBox(height: 16),
                  Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: buttons),
                  const SizedBox(height: 16),
                ], padding: const EdgeInsets.all(16))),
        ),
      ),
    );
  }
}

/// [sliver] from the second frame on, a screen of space before. Opening a long series built
/// the header and the first chapters in one frame, over a phone's budget; the page is still
/// sliding in, so nobody sees the chapters come a frame later. The space keeps the page longer
/// than the screen, as it will be, so nothing reacts to a short page meanwhile.
class _NextFrame extends StatefulWidget {
  final Widget sliver;
  const _NextFrame(this.sliver);
  @override
  State<_NextFrame> createState() => _NextFrameState();
}

class _NextFrameState extends State<_NextFrame> {
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _ready = true);
    });
  }

  @override
  Widget build(BuildContext context) =>
      _ready ? widget.sliver : SliverToBoxAdapter(child: SizedBox(height: MediaQuery.sizeOf(context).height));
}

/// "Continue: Chapter 12" on one line, or the verb over the chapter when that doesn't fit, so
/// a long name or large text never splits it mid-way.
class ReadLabel extends StatelessWidget {
  final String text;
  const ReadLabel(this.text, {super.key});
  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final style = DefaultTextStyle.of(context).style;
        final cut = text.indexOf(': ');
        final fits = (TextPainter(
                    text: TextSpan(text: text, style: style),
                    maxLines: 1,
                    textScaler: MediaQuery.textScalerOf(context),
                    textDirection: Directionality.of(context))
                  ..layout(maxWidth: box.maxWidth))
                .didExceedMaxLines ==
            false;
        if (fits || cut < 0) return Text(text, maxLines: 2, overflow: TextOverflow.ellipsis);
        return Text.rich(
            TextSpan(children: [
              TextSpan(text: text.substring(0, cut), style: Theme.of(context).textTheme.labelSmall?.copyWith(color: style.color)),
              TextSpan(text: '\n${text.substring(cut + 2)}'),
            ]),
            maxLines: 2,
            overflow: TextOverflow.ellipsis);
      });
}

class _BarButton extends StatelessWidget {
  final Widget icon;
  final String label;
  final VoidCallback? onTap;
  final String? short; // next to the icon; icon only without it
  const _BarButton(this.icon, this.label, this.onTap, {this.short});
  @override
  Widget build(BuildContext context) {
    if (iosStyle(context) && short == null) {
      // A round button inside the toolbar's glass capsule.
      return Tooltip(
        message: label,
        child: Semantics(
          button: true,
          label: label,
          excludeSemantics: true,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox.square(dimension: Glass.toolbar, child: Center(child: icon)),
          ),
        ),
      );
    }
    return _box(context);
  }

  Widget _box(BuildContext context) => Tooltip(
        message: label,
        child: Material(
          color: Palette(context).s.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(Radii.lg),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: SizedBox(
              width: short == null ? 52 : null,
              height: short == null ? 50 : null,
              child: short == null
                  ? Center(child: icon)
                  // Label under the icon, so three fit a narrow column whole.
                  : Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                        SizedBox(width: 26, height: 26, child: Center(child: icon)),
                        const SizedBox(height: 4),
                        Text(short!, maxLines: 2, textAlign: TextAlign.center, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.labelMedium),
                      ]),
                    ),
            ),
          ),
        ),
      );
}

/// Marked when one of the user's rules matches.
class TagChip extends StatelessWidget {
  final Tag tag;
  final String source;
  const TagChip(this.tag, this.source, {super.key});

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), text = Theme.of(context).textTheme;
    final v = app.settings.b('bl.enabled')
        ? judge(Gallery(source: source, id: '', title: '', tags: [tag]),
            [for (final r in app.settings.rules) if (r.field == BlField.tag) r], app.settings.disabledLists)
        : const Verdict();
    final listed = v.action != null;
    final strong = const {'artist', 'group', 'parody', 'character'}.contains(tag.ns);
    final desk = isDesktop(context);
    final color = listed ? p.s.errorContainer : strong ? p.s.secondaryContainer : p.raised;
    // On touch the chip answers 4 px around itself too, so with the gap it's a 48 px target.
    final gap = desk ? 0.0 : 4.0;
    return Tooltip(
      message: listed ? tr('{tag}: in your filters ({action})', {'tag': tag.key, 'action': tr(v.action!.name, const {}, 'action')}) : tag.key,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          // Rounded without clipping: a clip per chip, hundreds on a long series, made scrolling lag.
          customBorder: _Inset(gap, Radii.sm),
          onTap: app.settings.s('detail.tagTap') == 'menu'
              ? () => showTagMenu(context, tag, source)
              : app.sources.containsKey(source) ? () => openSearch(context, source, include: [tag.key]) : null,
          onLongPress: isDesktop(context)
              ? null
              : () {
                  haptic();
                  showTagMenu(context, tag, source);
                },
          onSecondaryTapUp: (d) => showTagMenu(context, tag, source, at: d.globalPosition),
          child: Padding(
            padding: EdgeInsets.all(gap),
            child: Ink(
              decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(Radii.sm)),
              padding: desk ? const EdgeInsets.symmetric(horizontal: 9, vertical: 5) : const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                if (listed) ...[Icon(Icons.filter_alt, size: 13, color: p.s.onErrorContainer), const SizedBox(width: 4)],
                Text(tag.name,
                    style: text.bodyMedium?.copyWith(
                        color: listed ? p.s.onErrorContainer : strong ? p.s.onSecondaryContainer : p.s.onSurface)),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// A rounded rectangle [inset] inside the box, so ink stays on the chip, not its margin.
class _Inset extends ShapeBorder {
  final double inset, radius;
  const _Inset(this.inset, this.radius);
  RRect _r(Rect r) => RRect.fromRectAndRadius(r.deflate(inset), Radius.circular(radius));
  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.zero;
  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) => Path()..addRRect(_r(rect));
  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) => Path()..addRRect(_r(rect));
  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {}
  @override
  ShapeBorder scale(double t) => _Inset(inset * t, radius * t);
}

/// A few lines until expanded.
class _About extends StatefulWidget {
  final String text;
  const _About(this.text);
  @override
  State<_About> createState() => _AboutState();
}

class _AboutState extends State<_About> {
  bool open = false;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodyMedium;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
      child: LayoutBuilder(builder: (context, box) {
        final long = (TextPainter(
                text: TextSpan(text: widget.text, style: style),
                maxLines: 5,
                textDirection: Directionality.of(context),
                textScaler: MediaQuery.textScalerOf(context))
              ..layout(maxWidth: box.maxWidth))
            .didExceedMaxLines;
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          open || !long ? SelectableText(widget.text, style: style) : Text(widget.text, style: style, maxLines: 5, overflow: TextOverflow.ellipsis),
          if (long)
            TextButton(
              style: TextButton.styleFrom(padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
              onPressed: () => setState(() => open = !open),
              child: Text(open ? tr('Less') : tr('More')),
            )
          else
            const SizedBox(height: 4),
        ]);
      }),
    );
  }
}

typedef _Content = Widget Function(List<Widget> head,
    {required EdgeInsets padding, double maxWidth, bool center, bool floating, ScrollController? controller, ScrollPhysics? physics});
