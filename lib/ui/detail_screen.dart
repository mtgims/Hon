import 'dart:async';

import 'dart:math';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/app.dart';
import '../core/blacklist.dart';
import '../core/downloads.dart';
import '../core/library.dart';
import '../core/local_pages.dart';
import '../core/models.dart';
import '../core/net.dart' show NetworkRefused;
import '../core/reading_mode.dart';
import '../core/telemetry.dart';
import '../core/l10n.dart';
import '../core/work.dart';
import '../sources/source.dart';
import 'chapter_dial.dart';
import 'chapters.dart';
import 'kit/kit.dart';
import 'linked_ui.dart';
import 'move_screen.dart' show openLibraryMove;
import 'gallery_card.dart';
import 'search_screen.dart';
import 'shelf_ui.dart';
import 'title_page.dart';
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

  /// The chapters' dial takes the place of the floating buttons while it's open.
  final _dialOpen = ValueNotifier(false);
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

  /// The site turned the cover away; [_coverTry] counts the times it was asked for again.
  var _refused = false, _coverTry = 0;

  Source? get src => app.sources[g.source];
  LibraryItem? get item => app.library.byKey[g.key] ?? _given;

  @override
  void initState() {
    super.initState();
    nav.refreshSignal.addListener(_onRefresh);
    // What was read in it comes from hon.db beside the chapter list, not after it.
    unawaited(app.openSeries(widget.gallery.seriesKey).then((_) async {
      // Its files are read where they are, and may not be there: the list is the library's.
      if (item case final it? when it.linked && g.chapters.isEmpty) {
        final s = await app.shelf.withStoredChapters(it.gallery);
        if (mounted && g.chapters.isEmpty && s.chapters.isNotEmpty) setState(() => g = s);
      }
    }));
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
    _dialOpen.dispose();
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
      if (await app.library.saveArt(it.path, bytes, d.thumb)) await app.library.scan(only: [it.path]);
    } on Exception {
      // Page 1 stays the cover.
    }
  }

  Future<void> _load() async {
    if (src == null) return;
    setState(() {
      loading = true;
      error = errorCode = null;
      if (_refused) _coverTry++;
      _refused = false;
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

  Future<void> _read({Spot? at}) async {
    await (g.isSeries ? continueSeries(context, g) : openReader(context, g, item: item, at: at));
    if (mounted) setState(() {});
  }

  /// Where an imported title went while its page was open.
  Gallery? get _movedOn => switch (app.shelf.whereNow(g.seriesKey)) { final k when k != g.seriesKey => app.shelf[k]?.gallery, _ => null };

  /// For a title of the library whose source isn't installed.
  Future<void> _findSource() async {
    if (_movedOn case final to?) {
      await Navigator.of(context).pushReplacement(MaterialPageRoute<void>(builder: (_) => DetailScreen(to)));
      return;
    }
    if (app.imported.any((x) => x.seriesKey == g.seriesKey)) {
      app.findImported([app.shelf[g.seriesKey]!.gallery]);
      return openLibraryMove(context);
    }
    return openLibraryMove(context, titles: [app.shelf[g.seriesKey]!.gallery], leave: true);
  }

  /// "Continue: Chapter 4" for a series, the page number otherwise.
  String _readLabel(int progress, {bool short = false}) {
    if (g.isSeries) return readLabel(g);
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
      showActions(anchor, [
        MenuAct.header(displayTitle(g)),
        ...libraryActions(anchor, g),
        if (g.isSeries) ...[
          MenuAct.header(tr('Automatic downloads')),
          for (final (value, name) in [(null, tr('As in settings')), ('always', tr('Always')), ('never', tr('Never'))])
            MenuAct(name, () => app.settings.pickDownloads(g.seriesKey, value), checked: app.settings.downloadsFor(g.seriesKey) == value),
        ],
      ]);

  Future<void> _delete() async {
    final it = item!;
    await deleteItem(context, it);
    if (!mounted || app.library.items.contains(it)) return;
    _given = null;
    Navigator.of(context).maybePop();
  }

  /// The selection bar sits over the scrolling part.
  Widget _selecting(Widget child) =>
      g.isSeries ? SelectionScope(selection: _sel, actions: (c) => chapterActions(c, g, _sel), child: child) : child;

  /// A saved gallery's cover, from its own files.
  Future<LocalPage?>? _localCover;
  late LocalPage? _local = item == null ? null : app.library.lastCover(item!);

  /// The cover its colours come from: the one it was opened with, so they don't change when the
  /// site's page brings another address for it.
  String _colorKey = '';

  void _findLocalCover(LibraryItem it) {
    _localCover = app.library.cover(it)
      ..then((c) {
        if (mounted && c != null) setState(() => _local = c);
      });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: Listenable.merge([app.settings, app.library, app.linked, app.history]), builder: (context, _) => Telemetry.time('detail.build', () => _build(context), () => {'n': g.chapters.length}));

  Widget _build(BuildContext context) {
    final p = Palette(context), text = Theme.of(context).textTheme, s = app.settings;
    final desk = isDesktop(context);
    final progress = app.history.of(g)?.page ?? 0;
    final it = item;
    if (it != null && _localCover == null) _findLocalCover(it);
    final local = it == null ? null : _local;
    final ImageProvider? art = local != null ? pageImage(local) : it == null && g.thumb.isNotEmpty ? AppImage.url(g.thumb, source: g.source) : null;
    if (_colorKey.isEmpty) {
      final keys = [coverKey(g, it), g.thumb];
      _colorKey = keys.firstWhere((k) => k.isNotEmpty && app.coverColors.known(k).$1, orElse: () => keys.first);
    }
    // The card's smaller cover, already loaded, shows until the full one arrives.
    final small = widget.gallery.thumb;
    Widget cover(BuildContext context, Size box, BoxFit fit, {bool blurred = false}) {
      final blank = ColoredBox(
          color: p.raised,
          child: it == null && small.isNotEmpty && small != g.thumb
              ? CoverImage(AppImage.url(small, source: g.source), fit: fit, gaplessPlayback: true)
              : const SizedBox.expand());
      if (art == null) return blank;
      final usual = CoverImage(BoxImage.of(context, art, box, fit),
          key: ValueKey(_coverTry),
          fit: fit,
          gaplessPlayback: true,
          frameBuilder: (_, child, frame, sync) => frame != null || sync ? child : blank,
          errorBuilder: (_, e, _) {
            if (e is NetworkRefused && !_refused) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) setState(() => _refused = true);
              });
            }
            return blank;
          });
      return blurred ? usual : LargeCover(g, key: ValueKey(_coverTry), item: it, fit: fit, ready: !loading, child: usual);
    }

    final look = switch (s.s('detail.cover')) { 'side' => CoverLook.side, 'none' => CoverLook.none, _ => CoverLook.poster };
    final readable = canRead(g, it);
    final shown = app.chapters.of(g).length;
    final read = g.isSeries && shown > 0 ? app.chapters.finishedCount(g) : 0;
    final newest = g.isSeries ? g.chapters.map((c) => c.posted).nonNulls.fold<DateTime?>(null, (a, b) => a == null || b.isAfter(a) ? b : a) : null;
    final language = g.language.split(', ').first;
    final figures = [
      if (g.rating > 0)
        TitleFigure(g.rating.toStringAsFixed(1), bold: g.rating.toStringAsFixed(1), icon: Icons.star_rounded, spoken: tr('Score: {n}', {'n': g.rating.toStringAsFixed(1)})),
      if (g.isSeries && shown > 0)
        TitleFigure(plural(shown, '1 chapter', '{n} chapters'), bold: '$shown')
      else if (g.pages > 0)
        TitleFigure(plural(g.pages, '1 page', '{n} pages'), bold: '${g.pages}'),
      if (read > 0) TitleFigure(plural(read, '1 read', '{n} read'), bold: '$read'),
      if (newest != null) TitleFigure(timeAgo(newest), icon: Icons.update_rounded, spoken: tr('Updated {time}', {'time': timeAgo(newest)})),
      if (g.favorites > 0)
        TitleFigure(shortCount(g.favorites), bold: shortCount(g.favorites), icon: Icons.favorite_rounded, spoken: '${tr('Favorites')}: ${g.favorites}'),
      if (language.isNotEmpty) TitleFigure(language[0].toUpperCase() + language.substring(1)),
    ].take(4).toList();
    // Each person once: who wrote it often drew it too.
    final named = <String>{};
    final people = [
      for (final t in g.tags)
        if ((t.ns == 'artist' || t.ns == 'group' || t.ns == 'author') && named.add(t.name.toLowerCase())) t,
    ];
    final pills = [src?.name ?? tr('Local'), if (g.category.isNotEmpty) g.category];
    // Beside the cover on a wide page, they're in sight already.
    final below = !desk && s.b('detail.bar') && !titleWide(context, MediaQuery.sizeOf(context).width);
    final buttons = _buttons(progress, readable, floating: below);
    final actions = [
      if (src != null) ...[
        IconButton(tooltip: tr('Copy link'), icon: const Icon(Icons.link), onPressed: () {
          Clipboard.setData(ClipboardData(text: '${src!.webUrl(g)}'));
          toast(context, tr('Link copied'));
        }),
        if (desk)
          IconButton(
              tooltip: tr('Open in browser'),
              icon: const Icon(Icons.open_in_browser),
              onPressed: () => launchUrl(src!.webUrl(g), mode: LaunchMode.externalApplication)),
      ],
      Builder(builder: (c) => IconButton(tooltip: tr('More'), icon: Icon(moreIcon(context)), onPressed: () => showGalleryMenu(c, g, ownPage: true, item: it))),
    ];
    final notice = missingNow(g, it) != null && !loading && error == null
        ? MissingNotice(g, padding: const EdgeInsets.only(bottom: 8))
        : loading
        ? const Padding(padding: EdgeInsets.only(bottom: 8), child: ProgressBar())
        : error == null && !_refused
            ? null
            : Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
                  Row(children: [
                    Icon(Icons.error_outline, color: p.s.error, size: 20),
                    const SizedBox(width: 10),
                    Expanded(child: SelectableText(error ?? '${NetworkRefused()}', style: TextStyle(color: p.s.error))),
                  ]),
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
              );
    final resume = progress > 0 && g.pages > 0 && !g.isSeries
        ? Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Row(children: [
              Expanded(
                child: ClipRRect(borderRadius: BorderRadius.circular(Radii.xs), child: ProgressBar(value: (progress + 1) / g.pages, height: 5)),
              ),
              const SizedBox(width: 12),
              Text('${progress + 1} / ${g.pages}', style: text.labelMedium?.copyWith(color: p.muted)),
              TextButton(onPressed: () => _read(at: chapterStart), child: Text(tr('Start over'))),
            ]),
          )
        : null;
    final about = TitleTab(tr('About'), aside: true, (context) => [SliverToBoxAdapter(child: _about(context, resume))]);
    final room = max(BarRoom.of(context), MediaQueryData.fromView(View.of(context)).viewPadding.bottom / uiScale);
    final page = TitlePage(
      title: displayTitle(g),
      altTitle: g.titleAlt,
      cover: it == null && g.thumb.isEmpty ? null : cover,
      look: look,
      pills: pills,
      people: people.isEmpty ? null : _People(people, g.source),
      figures: figures,
      buttons: below ? null : buttons,
      tags: _tags(context),
      actions: actions,
      tabs: [
        if (g.isSeries) TitleTab(tr('Chapters'), (context) => [_NextFrame(ChapterList(g, selection: _sel))]),
        about,
      ],
      notice: notice,
      onRefresh: _load,
      onCoverTap: readable ? _read : null,
      controller: _scroll,
      wrapScroll: _selecting,
      // Fixed rather than following the shell bar's fold, which would lay a long list out again
      // every frame.
      bottomRoom: below ? _barHeight + room - BarRoom.of(context) : 0,
    );
    return CoverTheme(colors: _colorKey.isEmpty ? null : (_colorKey, art), child: Scaffold(
      body: NotificationListener<DialOpened>(
        onNotification: (n) {
          _dialOpen.value = n.open;
          return true;
        },
        child: page,
      ),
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
                      }, Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                        child: Watch(
                          on: [_dialOpen, ...Motion.parts],
                          builder: (_, buttons) => IgnorePointer(
                            ignoring: _dialOpen.value,
                            child: ExcludeFocus(
                              excluding: _dialOpen.value,
                              child: AnimatedOpacity(opacity: _dialOpen.value ? 0 : 1, duration: Motion.of(Motion.medium), child: buttons),
                            ),
                          ),
                          child: buttons,
                        ),
                      )),
                    ),
                  ),
                ),
              ),
            ),
    ));
  }

  Widget _buttons(int progress, bool readable, {required bool floating}) => ListenableBuilder(
        listenable: Listenable.merge([app.downloads, app.downloads.part(g.key), app.library, app.shelf]),
        builder: (context, _) {
          final it = item, t = app.downloads.taskFor(g);
          final busy = t != null && t.status != DlStatus.failed && t.status != DlStatus.done;
          final total = t?.gallery.pages ?? 0;
          final kept = app.shelf.contains(g);
          return TitleButtons(
            floating: floating,
            main: !readable && app.sources.isNotEmpty && (kept || _movedOn != null)
                ? FilledButton.icon(icon: const Icon(Icons.travel_explore, size: 20), label: ReadLabel(tr('Find a source')), onPressed: _findSource)
                : FilledButton.icon(
                    icon: const Icon(Icons.menu_book, size: 20),
                    label: ReadLabel(_readLabel(progress, short: true)),
                    onPressed: readable ? _read : null,
                  ),
            side: [
              if (it != null && g.isSeries && src != null && !busy && !_allThere)
                TitleButton(const Icon(Icons.download), _downloadLabel, (_) => queueDownloads(context, [g])),
              if (it != null && !it.linked)
                TitleButton(const Icon(Icons.download_done), tr('Saved'), (at) => showActions(at, [
                      MenuAct.header(tr('Saved on this device')),
                      MenuAct(tr('Delete from disk…'), _delete, icon: Icons.delete_outline, danger: true),
                    ]), on: true)
              else if (src != null && (busy || !_allThere))
                busy
                    ? TitleButton(
                        Stack(alignment: Alignment.center, children: [
                          SizedBox(width: 30, height: 30, child: Spinner(strokeWidth: 3, value: t.done == 0 || total == 0 ? null : t.done / total)),
                          const Icon(Icons.close, size: 16),
                        ]),
                        tr('Cancel download ({done} of {n})', {'done': t.done, 'n': total}),
                        (_) => app.downloads.remove(t))
                    : TitleButton(Icon(t?.status == DlStatus.failed ? Icons.replay : Icons.download),
                        t?.status == DlStatus.failed ? tr('Retry download') : _downloadLabel, (_) => queueDownloads(context, [g])),
              TitleButton(Icon(kept ? Icons.bookmark : Icons.bookmark_border), kept ? tr('In library') : tr('Add to library'),
                  (at) => kept ? _libraryMenu(at) : addToLibrary(context, [g], tell: false),
                  on: kept),
              if (src?.canEditFavorites ?? false)
                TitleButton(Icon(favorite == true ? Icons.favorite : Icons.favorite_border),
                    favorite == true ? tr('Remove favorite') : tr('Add to favorites'), (_) => _favorite(),
                    on: favorite == true),
            ],
          );
        },
      );

  /// The tags, cut to the rows Settings › Gallery page › Tag rows allows until opened.
  Widget? _tags(BuildContext context) {
    final desk = isDesktop(context);
    final groups = <String, List<Tag>>{};
    const order = ['artist', 'group', 'parody', 'character', 'language', 'category', 'female', 'male', 'mixed', 'other', 'tag'];
    final sorted = [...g.tags]..sort((a, b) {
        int i(String n) => order.contains(n) ? order.indexOf(n) : 99;
        return i(a.ns).compareTo(i(b.ns));
      });
    for (final t in sorted) {
      groups.putIfAbsent(t.ns, () => []).add(t);
    }
    final labels = {'artist': tr('Artist'), 'author': tr('Author'), 'genre': tr('Genre'), 'theme': tr('Theme'), 'format': tr('Format'), 'demographic': tr('Demographic'), 'group': tr('Circle'), 'parody': tr('Parody'), 'character': tr('Characters'), 'language': tr('Language'), 'category': tr('Category'), 'female': tr('Female'), 'male': tr('Male'), 'mixed': tr('Mixed'), 'other': tr('Other'), 'tag': tr('Tags')};
    final above = !desk && app.settings.s('detail.tagLabels') == 'above';
    if (groups.isEmpty) return null;
    return LayoutBuilder(builder: (context, box) => FoldChips(
      rows: app.settings.d('detail.tagRows').round(),
      labelWidth: above || desk && box.maxWidth < 480 ? null : (desk ? 110 : 84),
      groups: [
        for (final e in groups.entries)
          ChipGroup(
            label: labels[e.key] ?? e.key,
            count: e.value.length,
            width: (context, i) => SmallChip.widthOf(context, e.value[i].name, leading: TagChip.listed(e.value[i], g.source) ? 13 : 0),
            chip: (i) => TagChip(e.value[i], g.source),
          ),
      ],
    ));
  }

  Widget _about(BuildContext context, Widget? resume) {
    final text = Theme.of(context).textTheme, it = item;
    Widget value(String v) => SelectableText(v);
    final rows = <(String, Widget)>[
      (tr('Source'), value([src?.name ?? tr('Local'), if (g.source != 'local') '#${g.shortId}'].join('  '))),
      if (g.pages > 0 && !g.isSeries) (tr('Pages'), value('${g.pages}')),
      if (g.category.isNotEmpty) (tr('Category'), value(g.category)),
      if (g.rating > 0) (tr('Rating'), value('${g.rating}')),
      if (g.favorites > 0) (tr('Favorites'), value('${g.favorites}')),
      if (g.uploader.isNotEmpty) (tr('Uploader'), value(g.uploader)),
      if (g.posted != null && g.posted!.year > 2000) (tr('Posted'), value(g.posted!.toIso8601String().substring(0, 10))),
      if (it != null) (tr('Saved in'), value(it.path)),
    ];
    final left = [
      ?resume,
      if (g.description.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: FoldText(g.description, limit: app.settings.d('detail.aboutLength').round(), style: text.bodyMedium?.copyWith(height: 1.5)),
        ),
    ];
    final right = [TitleHeading(tr('Information')), DetailsTable(rows)];
    return LayoutBuilder(builder: (context, box) {
      if (!aboutColumns(context, box.maxWidth) || left.isEmpty) return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [...left, ...right]);
      return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(flex: 3, child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: left)),
        const SizedBox(width: 48),
        Expanded(flex: 2, child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: right)),
      ]);
    });
  }
}

/// Who made it (the artist and circle tags), in the accent: a tap searches the source for one,
/// or asks whose when there are several.
class _People extends StatelessWidget {
  const _People(this.tags, this.source);
  final List<Tag> tags;
  final String source;

  @override
  Widget build(BuildContext context) {
    final p = Palette(context);
    final searchable = app.sources.containsKey(source);
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Builder(
        builder: (context) => InkWell(
          borderRadius: BorderRadius.circular(Radii.sm),
          onTap: !searchable
              ? null
              : () => tags.length == 1
                  ? openSearch(context, source, include: [tags.single.key])
                  : showActions(context, [
                      for (final t in tags)
                        MenuAct(tr('Titles by {name}', {'name': t.name}), () => openSearch(context, source, include: [t.key]), icon: Icons.person_outline),
                    ]),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Align(
              widthFactor: 1,
              alignment: AlignmentDirectional.centerStart,
              child: Text(tags.map((t) => t.name.replaceAll(' ', ' ')).join(', '),
                  style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: p.s.primary, fontWeight: FontWeight.w600)),
            ),
          ),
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
        final fits = !measureText(context, text, null, maxLines: 1, maxWidth: box.maxWidth).cut;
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

/// Marked when one of the user's rules matches.
class TagChip extends StatelessWidget {
  final Tag tag;
  final String source;
  const TagChip(this.tag, this.source, {super.key});

  static Verdict _verdict(Tag tag, String source) =>
      app.settings.b('bl.enabled') ? app.settings.ruleSet.judgeTag(tag, source) : const Verdict();

  /// Whether one of the user's rules matches [tag], which marks it.
  static bool listed(Tag tag, String source) => _verdict(tag, source).action != null;

  @override
  Widget build(BuildContext context) {
    final p = Palette(context);
    final v = _verdict(tag, source);
    final listed = v.action != null;
    final strong = const {'artist', 'group', 'parody', 'character'}.contains(tag.ns);
    final color = listed ? p.s.errorContainer : strong ? p.s.secondaryContainer : p.raised;
    return Tooltip(
      message: listed ? tr('{tag}: in your filters ({action})', {'tag': tag.key, 'action': tr(v.action!.name, const {}, 'action')}) : tag.key,
      child: SmallChip(
        tag.name,
        color: color,
        textColor: listed ? p.s.onErrorContainer : strong ? p.s.onSecondaryContainer : p.s.onSurface,
        leading: listed ? Icon(Icons.filter_alt, size: 13, color: p.s.onErrorContainer) : null,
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
      ),
    );
  }
}
