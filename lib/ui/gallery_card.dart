import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/deletions.dart';
import '../core/app.dart';
import '../core/blacklist.dart';
import '../core/library.dart';
import '../core/local_pages.dart';
import '../core/models.dart';
import '../core/l10n.dart';
import '../core/settings.dart' show Settings;
import '../core/shelf.dart' show ShelfEntry;
import '../core/summaries.dart' show TitleSummary;
import '../core/work.dart' show Stop;
import '../sources/source.dart';
import 'rule_editor.dart';
import 'chapters.dart';
import 'kit/kit.dart';
import 'linked_ui.dart';
import 'beside.dart' show Pick;
import 'detail_screen.dart';
import 'reader_screen.dart';
import 'best_versions.dart' show openVersions;
import 'search_screen.dart';
import 'shelf_ui.dart';
import 'tokens.dart';
import 'widgets.dart';
import 'navigation.dart';

void openDetail(BuildContext c, Gallery g, {LibraryItem? item}) => Navigator.of(c).push(
    MaterialPageRoute(builder: (_) => DetailScreen(g, item: item ?? app.library.byKey[g.key])));

String displayTitle(Gallery g) {
  final t = app.settings.s('grid.titleLang') == 'alt' && g.titleAlt.isNotEmpty ? g.titleAlt : g.title;
  return g.chapterTitle.isEmpty ? t : '$t · ${g.chapterTitle}';
}

/// Pages, a saved copy, or a series' chapters.
bool canRead(Gallery g, LibraryItem? it) => g.pages > 0 || it != null || g.isSeries;

/// Opens the reader at once, over everything; it shows a spinner while [load] fetches what it
/// shows (a series, a chapter, an archive's pages). [replace] swaps the open reader (next chapter).
/// Returns when the reader closes.
Future<void> openLoading(BuildContext context, String title, Future<Widget> Function() load, {bool replace = false}) {
  // A second tap before the first push lands.
  if (nav.readerOpening.value) return Future.value();
  nav.readerOpening.value = true;
  final route = MaterialPageRoute<void>(builder: (_) => ReaderLoading(title: title, load: load));
  final navigator = Navigator.of(context, rootNavigator: true);
  return replace ? navigator.pushReplacement<void, void>(route) : navigator.push<void>(route);
}

/// Opens the reader, resuming unless [at] is given. Series open where they were left off.
Future<void> openReader(BuildContext context, Gallery g, {LibraryItem? item, Spot? at, bool replace = false}) =>
    openLoading(context, g.title, () => readerFor(g, item: item, at: at), replace: replace);

/// The reader for [g], once its pages are known.
Future<Widget> readerFor(Gallery g, {LibraryItem? item, Spot? at}) async {
  if (g.isSeries) return seriesReader(item?.gallery ?? g);
  final pages = item == null ? null : await app.readingOn.saved(item);
  await app.openSeries(g.seriesKey);
  final spot = at ?? leftAt(g), saved = app.chapters.savedSeries(g.key);
  return ReaderScreen(g, pages: pages, start: spot.page, within: spot.within, chapters: g.chapter.isNotEmpty || saved != null ? app.readingOn.find : null, ending: app.readingOn.ending);
}

/// Where [g] opens: where it was left, unless the user wants the start.
Spot leftAt(Gallery g) {
  final h = app.history.of(g);
  return app.settings.b('reader.resume') && h != null && !h.marked ? h.spot : chapterStart;
}

void queueDownloads(BuildContext context, Iterable<Gallery> gs) {
  final added = gs.where(app.downloads.add).toList();
  final n = added.length;
  downloadedToLibrary(context, added, n == 0 ? tr('Already downloaded or queued') : plural(n, 'Added to downloads', '{n} added to downloads'));
}

void hideGalleries(BuildContext context, Iterable<Gallery> gs) {
  final before = app.settings.rules;
  final after = app.settings.rules = [
    ...before,
    for (final g in gs) BlRule(field: BlField.id, pattern: g.id, sources: {g.source}, list: tr('Hidden galleries')),
  ];
  toast(context, plural(gs.length, 'Gallery hidden', '{n} galleries hidden'),
      undo: () => app.settings.editRules(after, before));
}

/// Search it, or add it to a blacklist.
Future<void> showTagMenu(BuildContext context, Tag t, String source, {Offset? at}) {
  void quick(BlAction a) {
    final before = app.settings.rules;
    final after = app.settings.rules = [...before, BlRule(pattern: t.key, action: a)];
    toast(context, tr('“{tag}” added to your filters ({action})', {'tag': t.key, 'action': tr(a.name, const {}, 'action')}), undo: () => app.settings.editRules(after, before));
  }

  return showActions(context, at: at, [
    MenuAct.header(t.key),
    if (app.sources.containsKey(source)) ...[
      MenuAct(tr('Search this tag'), () => openSearch(context, source, include: [t.key]), icon: Icons.search),
      MenuAct(tr('Search without this tag'), () => openSearch(context, source, exclude: [t.key]), icon: Icons.search_off),
    ],
    MenuAct(tr('Copy'), () => Clipboard.setData(ClipboardData(text: t.key)), icon: Icons.copy),
    const MenuAct.divider(),
    MenuAct.header(tr('Add to my filters')),
    MenuAct(tr('Hide'), () => quick(BlAction.hide), icon: Icons.visibility_off_outlined),
    MenuAct(tr('Blur'), () => quick(BlAction.blur), icon: Icons.blur_on),
    MenuAct(tr('Dim'), () => quick(BlAction.dim), icon: Icons.opacity),
    MenuAct(tr('Always allow'), () => quick(BlAction.allow), icon: Icons.verified_outlined),
    MenuAct(tr('Custom rule…'), () => editRule(context, BlRule(pattern: t.key)), icon: Icons.tune),
  ]);
}

Future<void> deleteItem(BuildContext context, LibraryItem it) async {
  if (!await confirm(context, tr('Delete from disk?'), displayTitle(it.gallery), ok: tr('Delete'), danger: true)) return;
  if (context.mounted) deleteNow(context, [it]);
}

/// Deletes the files of [items], and offers to undo it for a moment. [removed]: taken out of the
/// library with them.
void deleteNow(BuildContext context, List<LibraryItem> items, {List<ShelfEntry> removed = const []}) {
  final to = ScaffoldMessenger.of(context), d = app.deleteFiles(items, removed: removed);
  final said = removed.isNotEmpty
      ? tr('Removed and deleted')
      : items.every((i) => i.gallery.chapter.isNotEmpty)
          ? plural(items.length, 'Deleted 1 chapter', 'Deleted {n} chapters')
          : plural(items.length, 'Deleted 1 title', 'Deleted {n} titles');
  offerUndo(to, d, said);
}

/// Says what [d] deleted, and offers to undo it for a moment.
void offerUndo(ScaffoldMessengerState to, Deletion d, String said) {
  showToast(to, said, const Duration(seconds: 6), action: (tr('Undo'), () => d.undo() ? null : showToast(to, tr('Already deleted'), const Duration(seconds: 3))));
  unawaited(d.done.then((failed) {
    if (failed.isEmpty || !to.mounted) return;
    final (it, e) = failed.first;
    showToast(to, tr('Could not delete {title}: {error}', {'title': displayTitle(it.gallery), 'error': e}), const Duration(seconds: 6));
  }));
}

/// Empty lets the site pick; null means cancelled.
Future<String?> pickFavoriteFolder(BuildContext context, Source s) async {
  if (!s.hasFavoriteFolders || !app.settings.b('fav.askFolder')) return '';
  final List<FavoriteFolder> l;
  try {
    l = await s.favoriteFolders();
  } catch (e) {
    if (context.mounted) toast(context, '$e');
    return null;
  }
  if (l.isEmpty || !context.mounted) return '';
  String? picked;
  await showActions(context, [
    MenuAct.header(tr('Add to which folder?')),
    for (final f in l)
      MenuAct(f.name, () => picked = f.id, icon: Icons.folder_outlined, hint: f.count > 0 ? '${f.count}' : ''),
  ]);
  return picked;
}

/// [ownPage]: opened from the title's own page, which has no page of details to go to.
Future<void> showGalleryMenu(BuildContext context, Gallery g,
    {bool ownPage = false, Offset? at, LibraryItem? item, VoidCallback? select, List<MenuAct> extra = const []}) {
  final src = app.sources[g.source];
  final it = item ?? app.library.byKey[g.key];
  final rule = app.settings.verdict(g, 'browse').rule;
  final touch = !isDesktop(context);
  return showActions(context, at: at, top: touch ? _SheetHead(g, it) : null, [
    MenuAct.header(displayTitle(g)),
    MenuAct(tr('Read'), !canRead(g, it) ? null : () => openReader(context, g, item: it), icon: Icons.menu_book, quick: true),
    if (!ownPage) MenuAct(tr('Details'), () => openDetail(context, g, item: it), icon: Icons.info_outline, quick: true),
    if (src != null && (it == null || g.isSeries))
      MenuAct(g.isSeries ? (it == null ? tr('Download all chapters') : tr('Download new chapters')) : tr('Download'), () => queueDownloads(context, [g]),
          icon: Icons.download, quick: true, short: g.isSeries ? (it == null ? tr('Download all') : tr('Download new')) : null),
    if (select != null) MenuAct(tr('Select'), select, icon: Icons.check_circle_outline, quick: true),
    ...libraryActions(context, g),
    if (src != null && app.shelf.contains(g) && app.sources.length > 1)
      MenuAct(tr('Compare sources'), () => openVersions(context, g), icon: Icons.compare_arrows),
    if ((src?.canEditFavorites ?? false) && src!.isFavorite(g) == true)
      MenuAct(tr('Remove from favorites'), () async {
        try {
          await src.setFavorite(g, false);
          if (context.mounted) toast(context, tr('Removed from favorites'));
        } catch (e) {
          if (context.mounted) toast(context, '$e');
        }
      }, icon: Icons.favorite)
    else if (src?.canEditFavorites ?? false)
      MenuAct(tr('Add to favorites'), () async {
        try {
          final folder = await pickFavoriteFolder(context, src!);
          if (folder == null) return;
          await src.setFavorite(g, true, folder: folder);
          if (context.mounted) toast(context, tr('Added to favorites'));
        } catch (e) {
          if (context.mounted) toast(context, '$e');
        }
      }, icon: Icons.favorite_outline),
    if (src != null) ...[
      const MenuAct.divider(),
      for (final a in g.tagsIn('artist').take(2))
        MenuAct(tr('More by {artist}', {'artist': a}), () => openSearch(context, g.source, include: ['artist:$a']), icon: Icons.brush_outlined),
      MenuAct(tr('Copy link'), () {
        Clipboard.setData(ClipboardData(text: '${src.webUrl(g)}'));
        toast(context, tr('Link copied'));
      }, icon: Icons.link),
      MenuAct(tr('Open in browser'), () => launchUrl(src.webUrl(g), mode: LaunchMode.externalApplication), icon: Icons.open_in_browser),
      for (final o in elsewhere(g, app.sources))
        MenuAct(tr('Open in {site}', {'site': o.name}), () => openDetail(context, galleryOn(g, o)), icon: Icons.swap_horiz),
      const MenuAct.divider(),
      if (rule != null)
        MenuAct(tr('Edit matching rule: {rule}', {'rule': rule.pattern}), () => editRule(context, rule, existing: rule), icon: Icons.rule),
      MenuAct(tr('Hide this gallery'), () => hideGalleries(context, [g]), icon: Icons.visibility_off_outlined),
    ],
    if (extra.isNotEmpty) ...[const MenuAct.divider(), ...extra],
    if (it != null) ...[
      const MenuAct.divider(),
      if (!Platform.isAndroid && !Platform.isIOS)
        MenuAct(tr('Open folder'), () => launchUrl(Uri.directory(it.isArchive ? File(it.path).parent.path : it.path)), icon: Icons.folder_open),
      if (!it.linked) MenuAct(tr('Delete from disk…'), () async {
        await deleteItem(context, it);
        if (ownPage && context.mounted && it.gallery.source == 'local' && !app.shelf.contains(it.gallery)) await Navigator.of(context).maybePop();
      }, icon: Icons.delete_outline, danger: true),
    ],
  ]);
}

/// Cover, title and key facts above a sheet's actions.
class _SheetHead extends StatelessWidget {
  final Gallery g;
  final LibraryItem? item;
  const _SheetHead(this.g, this.item);
  @override
  Widget build(BuildContext context) {
    final p = Palette(context), text = Theme.of(context).textTheme;
    final blurred = app.settings.verdict(g, 'browse').action == BlAction.blur;
    Widget cover = GalleryCover(g, item: item, width: 64);
    if (blurred) cover = blurredCover(cover);
    return Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
      ClipRRect(borderRadius: BorderRadius.circular(Radii.sm), child: SizedBox(width: 56, height: 78, child: cover)),
      const SizedBox(width: 14),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          TitleText(displayTitle(g), maxLines: 2, style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700, height: 1.3)),
          const SizedBox(height: 4),
          Text([
            if (g.tagsIn('artist').isNotEmpty) g.tagsIn('artist').first,
            if (g.isSeries) _chapterCount(g) else if (g.pages > 0) plural(g.pages, '1 page', '{n} pages'),
            if (g.language.isNotEmpty) g.language,
            app.sources[g.source]?.name ?? tr('Local'),
          ].join('  ·  '), maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodySmall?.copyWith(color: p.muted)),
        ]),
      ),
    ]);
  }
}

/// [cover] as a "Blur" filter shows it.
Widget blurredCover(Widget cover) {
  final b = app.settings.d('bl.blur');
  return ClipRect(child: ImageFiltered(imageFilter: ui.ImageFilter.blur(sigmaX: b, sigmaY: b), child: cover));
}

/// A row for [gallery] as the user's filters show it: [builder] gets its cover and name, blurred
/// and unnamed until a tap when they blur it, and what a tap does; the whole row dimmed when they
/// dim it.
class FilteredRow extends StatefulWidget {
  final Gallery gallery;

  /// Which filter setting applies, as for [Settings.verdict].
  final String where;
  final Widget cover;
  final VoidCallback onTap;
  final Widget Function(BuildContext context, Widget cover, String name, VoidCallback onTap) builder;
  const FilteredRow(this.gallery, {super.key, this.where = 'browse', required this.cover, required this.onTap, required this.builder});
  @override
  State<FilteredRow> createState() => _FilteredRowState();
}

class _FilteredRowState extends State<FilteredRow> {
  var _revealed = false;

  @override
  Widget build(BuildContext context) => Watch(
        on: [for (final k in const [...Settings.filterParts, 'grid.']) app.settings.part(k)],
        builder: (context, _) {
          final g = widget.gallery, action = _revealed ? null : app.settings.verdict(g, widget.where).action;
          final row = action == BlAction.blur
              ? widget.builder(context, blurredCover(widget.cover), tr('Blurred by your filters'), () => setState(() => _revealed = true))
              : widget.builder(context, widget.cover, displayTitle(g), widget.onTap);
          return action == BlAction.dim ? Opacity(opacity: app.settings.d('bl.dim'), child: row) : row;
        },
      );
}

/// From disk when the gallery is saved.
/// [g]'s cover in [CoverColors]: the saved copy's own, or the site's.
String coverKey(Gallery g, LibraryItem? item) => item != null ? 'local:${item.path}' : g.thumb;

class GalleryCover extends StatelessWidget {
  final Gallery g;
  final LibraryItem? item;
  final double width; // when the box doesn't give one
  final BoxFit fit;

  /// Drawn large: with the source's larger picture once it's in.
  final bool large;
  const GalleryCover(this.g, {super.key, this.item, required this.width, this.fit = BoxFit.cover, this.large = false});

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), it = item;
    final away = it != null && app.library.isAway(it);
    final site = (away || (it?.linked ?? false)) && g.thumb.isNotEmpty ? AppImage.url(g.thumb, source: g.source) : null;
    Widget img(ImageProvider i, {ImageProvider? instead}) => LayoutBuilder(
          // Tried again once the library's folder is back.
          key: ValueKey(away),
          builder: (context, box) {
          final w = box.maxWidth.isFinite ? box.maxWidth : width;
          final h = box.maxHeight.isFinite ? box.maxHeight : w * 2;
          return CoverImage(
              BoxImage.of(context, i, Size(w, h), fit),
              fit: fit,
              colorKey: coverKey(g, it),
              gaplessPlayback: true,
              filterQuality: FilterQuality.medium,
              errorBuilder: (_, _, _) => instead == null ? const NoCover() : img(instead));
        });
    final cover = ColoredBox(
      color: p.raised,
      child: it != null
          ? FutureBuilder<LocalPage?>(
              future: app.library.cover(it),
              initialData: app.library.lastCover(it),
              builder: (_, f) => f.data != null
                  ? img(pageImage(f.data!), instead: site)
                  : f.connectionState != ConnectionState.done ? const SizedBox()
                  : site != null ? img(site) : const NoCover())
          : g.thumb.isEmpty ? const NoCover() : img(AppImage.url(g.thumb, source: g.source)),
    );
    if (large) return LargeCover(g, item: it, fit: fit, find: true, child: cover);
    // The larger one may be other artwork: a title drawn with it somewhere has it everywhere.
    return ListenableBuilder(
      listenable: _largeCover,
      builder: (_, _) => _hasLarge(g) ? LargeCover(g, item: it, fit: fit, small: true, child: cover) : cover,
    );
  }
}

bool _hasLarge(Gallery g) => app.catalogueCovers.of(g) != null || app.largeCovers.drawn(g);

Listenable get _largeCover =>
    Listenable.merge([app.catalogueCovers, app.largeCovers, app.settings.part('detail.largePicture'), app.settings.part('catalogue.on')]);

/// [child], the cover [g] has, until its source's larger picture is in and may be shown.
class LargeCover extends StatefulWidget {
  const LargeCover(this.g, {super.key, this.item, required this.fit, this.find = false, this.ready = true, this.small = false, required this.child});
  final Gallery g;
  final LibraryItem? item;
  final BoxFit fit;

  /// Asks the source for the larger picture's address when the library doesn't have it.
  final bool find;

  /// Whether [g] is all there is to know of the title, enough to look for it elsewhere.
  final bool ready;

  /// Drawn small: only a larger picture that's known already.
  final bool small;
  final Widget child;

  @override
  State<LargeCover> createState() => _LargeCoverState();
}

class _LargeCoverState extends State<LargeCover> {
  var _may = false, _asked = false;

  /// The larger one was known from the start, so the other isn't shown before it; only for a
  /// moment, as it may have to be fetched again, or be out of reach.
  late var _blank = _hasLarge(widget.g);
  Timer? _blankEnds;
  var _stop = Stop();
  Timer? _finding;

  @override
  void initState() {
    super.initState();
    if (_blank) _blankEnds = Timer(const Duration(milliseconds: 400), () => setState(() => _blank = false));
    _ask();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _find();
  }

  /// Once it has been on screen a moment: not for covers only swiped past.
  void _find() {
    _finding?.cancel();
    if (widget.small || !widget.ready || !TickerMode.valuesOf(context).enabled) return;
    _finding = Timer(const Duration(milliseconds: 600), () async {
      final stop = _stop;
      if (widget.find && widget.g.cover.isEmpty) await app.largeCovers.find(widget.g, stop: stop);
      if (!mounted || stop.stopped || context.size == null) return;
      final px = context.size!.width * MediaQuery.devicePixelRatioOf(context);
      await app.catalogueCovers.find(app.shelf[widget.g.seriesKey]?.gallery ?? widget.g, widget.item, px, stop: stop);
    });
  }

  @override
  void didUpdateWidget(LargeCover old) {
    super.didUpdateWidget(old);
    final a = old.g, b = widget.g;
    if (old.ready != widget.ready) _find();
    if (a.key == b.key && a.cover == b.cover && a.thumb == b.thumb && old.item?.art?.path == widget.item?.art?.path && (old.item == null) == (widget.item == null)) return;
    _stop.stop();
    _stop = Stop();
    _ask();
    _find();
  }

  void _ask() {
    final stop = _stop;
    switch (app.largeCovers.mayReplace(widget.g, widget.item, stop: stop)) {
      case final bool may:
        _may = may;
        _asked = true;
      case final Future<bool> later:
        _may = _asked = false;
        later.then((may) {
          if (!mounted || stop.stopped) return;
          setState(() {
            _may = may;
            _asked = true;
          });
        });
    }
  }

  @override
  void dispose() {
    _finding?.cancel();
    _blankEnds?.cancel();
    _stop.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final g = widget.g;
    final blank = ColoredBox(color: Palette(context).raised, child: const SizedBox.expand());
    if (!_may) return _asked || !_blank ? widget.child : blank;
    final none = g.cover.isEmpty || g.cover == g.thumb || widget.small && !app.largeCovers.drawn(g);
    final meanwhile = _blank ? blank : null;
    final sources = none
        ? widget.child
        : _over(widget.child, AppImage.url(g.cover, source: g.source),
            colorKey: coverKey(g, widget.item), meanwhile: meanwhile, onDrawn: () => app.largeCovers.drew(g));
    return ListenableBuilder(
      listenable: _largeCover,
      builder: (_, _) => switch (app.catalogueCovers.of(g)) {
        final url? => _over(sources, AppImage.url(url), colorKey: coverKey(g, widget.item), meanwhile: meanwhile),
        null => sources,
      },
    );
  }

  /// [image] once it's in; [below] when it can't be had, and until then, or [meanwhile].
  Widget _over(Widget below, AppImage image, {String? colorKey, Widget? meanwhile, VoidCallback? onDrawn}) => LayoutBuilder(
      builder: (context, box) => CoverImage(
            BoxImage.of(context, image, box.biggest, widget.fit),
            fit: widget.fit,
            colorKey: colorKey,
            gaplessPlayback: true,
            frameBuilder: (_, child, frame, sync) {
              if (frame == null && !sync) return meanwhile ?? below;
              if (onDrawn != null) scheduleMicrotask(onDrawn);
              return child;
            },
            errorBuilder: (_, _, _) => below,
          ));
}

/// "36 left", or what there is of one not started.
String howFar(Gallery g, TitleSummary s) {
  if (s.total == 0) return '';
  if (s.done >= s.total) return tr('Finished', const {}, 'title');
  if (g.isSeries) return s.done == 0 ? plural(s.total, '1 chapter', '{n} chapters') : plural(s.unread ?? s.total - s.done, '1 left', '{n} left');
  return s.done == 0 ? plural(s.total, '1 page', '{n} pages') : tr('Page {page} of {pages}', {'page': s.done + 1, 'pages': s.total});
}

class GalleryCard extends StatefulWidget {
  final Gallery gallery;
  final String where; // browse | favorites | library | none
  final LibraryItem? item;
  final String? note;
  final Selection? selection;
  final List<MenuAct> extra;

  /// How far it's read, shown on the cover in the library.
  final TitleSummary? summary;

  /// The "in your library" badge; off by default in the library itself.
  final bool? markKept;

  /// On a wide desktop: a click shows the title beside the list, a double one reads on.
  final Pick? pick;

  /// What the card is to [pick] and, by its key, to [selection], when that's not its own key and
  /// gallery.
  final (String, Object)? pickAs;

  /// In place of reading on (a double click, Enter) and of the title's menu.
  final VoidCallback? onOpen;
  final void Function(Offset? at)? onMenu;

  /// Drawn as a row of a list instead, given the cover and the name to show.
  final Widget Function(BuildContext context, Widget cover, String name)? row;
  const GalleryCard(this.gallery,
      {super.key, this.where = 'browse', this.item, this.note, this.selection, this.extra = const [], this.summary, this.markKept, this.pick, this.pickAs, this.onOpen, this.onMenu, this.row});
  @override
  State<GalleryCard> createState() => _GalleryCardState();
}

class _GalleryCardState extends State<GalleryCard> {
  bool revealed = false, hover = false, focused = false;

  Gallery get g => widget.gallery;

  // Each card follows the selection itself and redraws only when it flips, so a tap doesn't
  // rebuild the whole grid.
  bool get _selected => widget.selection?.keys.contains(_key) ?? false;
  late bool _wasSelected = _selected;

  /// While others are selected, one that isn't doesn't look it, whether shown or focused.
  bool get _selecting => widget.selection?.active ?? false;
  late bool _wasSelecting = _selecting;
  (String, Object) get _pickAs => widget.pickAs ?? (g.key, g);
  String get _key => _pickAs.$1;
  bool get _picked => widget.pick != null && widget.pick!.key == _pickAs.$1;
  late bool _wasPicked = _picked;
  final _node = FocusNode();
  void _pickChanged() {
    final shown = !revealed && (widget.pick?.revealed.contains(g.key) ?? false);
    if (_picked != _wasPicked || shown) {
      setState(() {
        _wasPicked = _picked;
        revealed = revealed || shown;
      });
    }
  }

  void _selectionChanged() {
    if (_selected != _wasSelected || (_selecting != _wasSelecting && (_picked || focused))) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    widget.selection?.addListener(_selectionChanged);
    widget.pick?.addListener(_pickChanged);
    revealed = widget.pick?.revealed.contains(g.key) ?? false;
  }

  @override
  void didUpdateWidget(GalleryCard old) {
    super.didUpdateWidget(old);
    if (old.pick != widget.pick) {
      old.pick?.removeListener(_pickChanged);
      widget.pick?.addListener(_pickChanged);
    }
    if (old.selection != widget.selection) {
      old.selection?.removeListener(_selectionChanged);
      widget.selection?.addListener(_selectionChanged);
    }
  }

  @override
  void dispose() {
    widget.selection?.removeListener(_selectionChanged);
    widget.pick?.removeListener(_pickChanged);
    _node.dispose();
    super.dispose();
  }

  Widget _cover(BuildContext context) {
    final s = app.settings;
    return GalleryCover(g, item: widget.item, width: coverWidth(context), fit: s.s('grid.fit') == 'contain' ? BoxFit.contain : BoxFit.cover);
  }

  Widget _badge(String t, {IconData? icon, Color? color, Color ink = Colors.white}) => Container(
        margin: const EdgeInsets.only(left: 4, top: 4),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(color: color ?? Colors.black.withValues(alpha: .78), borderRadius: BorderRadius.circular(Radii.xs)),
        child: icon != null
            ? Icon(icon, size: 14, color: Colors.white)
            : Text(t, style: TextStyle(color: ink, fontSize: TextSizes.badge, fontWeight: FontWeight.w600)),
      );

  void _tap(bool blurred) {
    if (widget.selection?.click(_key, shown: widget.pick?.key) ?? false) return;
    if (widget.pick case final pick?) {
      _node.requestFocus();
      if (blurred) pick.reveal(g.key);
      if (pick.click(_pickAs.$1, _pickAs.$2)) _read();
      return;
    }
    if (blurred) return setState(() => revealed = true);
    openDetail(context, g, item: widget.item);
  }

  void _read() {
    if (widget.onOpen case final open?) return open();
    final it = widget.item ?? app.library.byKey[g.key];
    if (canRead(g, it)) openReader(context, g, item: it);
  }

  void _menu([Offset? at]) => widget.onMenu != null ? widget.onMenu!(at) : showGalleryMenu(context, g, at: at, item: widget.item, select: widget.selection == null ? null : () => widget.selection!.toggle(_key), extra: widget.extra);

  void _longPress() {
    haptic();
    final sel = widget.selection;
    if (sel != null && sel.active) return sel.extendTo(_key);
    final it = widget.item ?? app.library.byKey[g.key];
    switch (app.settings.s('grid.longPress')) {
      case 'select' when sel != null:
        sel.toggle(_key);
      case 'read' when canRead(g, it):
        openReader(context, g, item: it);
      case 'download' when app.sources.containsKey(g.source) && (it == null || g.isSeries):
        queueDownloads(context, [g]);
      case 'none':
        return;
      default:
        _menu();
    }
  }

  Widget _quick(IconData i, String tip, VoidCallback f) => Padding(
        padding: const EdgeInsets.only(left: 4),
        child: Tooltip(
          message: tip,
          child: Material(
            color: Colors.black.withValues(alpha: .8),
            borderRadius: BorderRadius.circular(Radii.sm),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
                canRequestFocus: false,
                onTap: f,
                child: Padding(padding: const EdgeInsets.all(6), child: Icon(i, size: 18, color: Colors.white))),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final s = app.settings, layout = GridLayout.of(context), p = Palette(context);
    final desk = isDesktop(context);
    final v = revealed ? null : s.verdict(g, widget.where).action;
    final lines = s.i('grid.titleLines');
    final text = Theme.of(context).textTheme;
    final saved = app.library.byKey.containsKey(g.key);
    final selected = _wasSelected = _selected, picked = _wasPicked = _picked, selecting = _wasSelecting = _selecting;
    final blurred = v == BlAction.blur;

    Widget cover = _cover(context);
    if (blurred) cover = blurredCover(cover);
    final left = widget.summary?.unread;
    // Over the cover there's room to say it under the title.
    final line = layout == 'overlay' && s.b('grid.badgeUnread') && widget.summary != null && !blurred ? howFar(g, widget.summary!) : '';
    final counts = line.isNotEmpty;
    final unread = !counts && s.b('grid.badgeUnread') && g.isSeries && (left ?? 0) > 0;
    final done = g.isSeries && left == 0 && !s.b('grid.badgeDone');
    final badges = <Widget>[
      if (widget.item?.linked ?? false)
        ListenableBuilder(
            listenable: app.linked,
            builder: (_, _) => switch (app.linked.missing(g.seriesKey)) { final gone? => _badge('', icon: missingIcon(gone)), null => const SizedBox.shrink() })
      else if (missingNow(g, widget.item) case final gone?)
        _badge('', icon: missingIcon(gone)),
      if (unread) _badge('$left', color: p.s.primary, ink: p.s.onPrimary),
      if (s.b('grid.badgeLibrary') && (widget.markKept ?? widget.where != 'library'))
        _InLibrary(g, child: _badge('', icon: Icons.bookmark)),
      if (saved && switch (s.s('grid.saved')) { 'always' => true, 'never' => false, _ => widget.where != 'library' } && !(widget.item?.linked ?? false)) _badge('', icon: Icons.download_done),
      // One chapter count: what's left to read, else the total.
      if (s.b('grid.badgePages') && g.isSeries && (!counts || left == 0) && !unread && !done) _badge(_chapterCount(g))
      else if (s.b('grid.badgePages') && !g.isSeries && !counts && g.pages > 0) _badge('${g.pages}p'),
      if (g.language.isNotEmpty && !done && switch (s.s('grid.language')) { 'always' => true, 'never' => false, _ => g.language != app.shelf.usualLanguage }) _badge(g.language),
      if (s.b('grid.badgeSource')) _badge(app.sources[g.source]?.name ?? tr('Local')),
      if (s.b('grid.badgeRating') && (g.rating > 0 || g.favorites > 0))
        _badge(g.rating > 0 ? '★ ${g.rating.toStringAsFixed(1)}' : '♡ ${g.favorites}'),
    ];
    final name = blurred ? tr('Blurred by your filters') : displayTitle(g);
    Widget title(TextStyle? st) => Tooltip(
        message: desk ? name : '',
        waitDuration: Delays.coverTooltip,
        child: TitleText(name, maxLines: lines, style: st));
    // Its buttons are beside the list when it's shown there.
    final quick = desk && widget.pick == null && widget.row == null && s.b('grid.hover') && hover && !blurred
        ? Row(mainAxisSize: MainAxisSize.min, children: [
            if (canRead(g, widget.item))
              _quick(Icons.menu_book, tr('Read'), () => openReader(context, g, item: widget.item ?? app.library.byKey[g.key])),
            if (app.sources.containsKey(g.source) && (!saved || g.isSeries))
              _quick(Icons.download, g.isSeries ? tr('Download chapters') : tr('Download'), () => queueDownloads(context, [g])),
            Builder(builder: (c) => _quick(Icons.more_horiz, tr('More'), () {
                  final b = c.findRenderObject() as RenderBox;
                  _menu(b.localToGlobal(Offset(0, b.size.height)));
                })),
          ])
        : null;

    Widget body;
    if (widget.row case final row?) {
      body = row(context, cover, name);
    } else if (layout == 'list') {
      body = Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        AspectRatio(aspectRatio: s.d('grid.aspect'), child: cover),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 10, 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              title(text.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              Text([
                ?widget.note,
                if (g.tagsIn('artist').isNotEmpty) g.tagsIn('artist').join(', '),
                if (g.isSeries) _chapterCount(g) else if (g.pages > 0) plural(g.pages, '1 page', '{n} pages'),
                if (g.language.isNotEmpty) g.language,
                if (g.rating > 0) '★ ${g.rating}',
                if (g.favorites > 0) '♡ ${g.favorites}',
                app.sources[g.source]?.name ?? tr('Local'),
              ].join('  ·  '), maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodySmall?.copyWith(color: p.muted)),
              if (!blurred)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: ClipRect(
                      child: Text([for (final t in g.tags.where((t) => t.ns != 'language')) t.name].join(', '),
                          overflow: TextOverflow.fade, style: text.bodySmall?.copyWith(color: p.muted)),
                    ),
                  ),
                ),
            ]),
          ),
        ),
        if (quick != null) Padding(padding: const EdgeInsets.all(8), child: Align(alignment: Alignment.topCenter, child: quick)),
      ]);
    } else {
      body = Stack(fit: StackFit.expand, children: [
        if (layout == 'overlay')
          TitledCover(
            cover: cover,
            title: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              title(text.bodySmall?.copyWith(color: Colors.white, fontWeight: counts ? FontWeight.w700 : FontWeight.w600)),
              if (counts) Text(line, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.labelSmall?.copyWith(color: Colors.white.withValues(alpha: .85))),
            ]),
          )
        else
          cover,
        Positioned(top: 2, right: 6, left: 2, child: Wrap(alignment: WrapAlignment.end, children: badges)),
        if (widget.note != null) Positioned(left: 2, bottom: 6, child: _badge(widget.note!)),
        if (quick != null) Positioned(right: 6, bottom: 6, child: quick),
      ]);
      if (layout == 'cover') {
        body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Expanded(child: body),
          SizedBox(
            height: captionHeight(context),
            child: Padding(
                padding: const EdgeInsets.fromLTRB(9, 7, 9, 0),
                child: title(text.bodySmall?.copyWith(color: p.s.onSurface, height: 1.35))),
          ),
        ]);
      }
    }
    if (v == BlAction.dim) body = Opacity(opacity: s.d('bl.dim'), child: body);

    final strong = selected || (focused || picked) && !selecting, asRow = widget.row != null;
    final (rowColor, rowSide) = ListColumns.look(context, selected: selected, picked: picked && !selecting, focused: focused, selecting: selecting, hover: hover);
    final card = Material(
      color: asRow
          ? rowColor
          : hover ? p.s.surfaceContainerHigh : p.card,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(asRow ? Radii.sm : s.d('grid.radius')),
        side: asRow
            ? rowSide
            : strong
            ? BorderSide(color: p.s.primary, width: 2.5)
            : focused ? BorderSide(color: p.s.outline, width: 2.5)
            : hover && desk ? BorderSide(color: p.s.outline, width: 1.5) : layout == 'list' ? p.side : BorderSide.none,
      ),
      child: InkWell(
        focusNode: _node,
        onTap: () => _tap(blurred),
        onLongPress: desk ? null : _longPress,
        onSecondaryTapUp: (d) => _menu(d.globalPosition),
        onHover: (h) => setState(() => hover = h),
        onFocusChange: (f) {
          setState(() => focused = f);
          if (f) widget.pick?.show(_pickAs.$1, _pickAs.$2);
        },
        child: Stack(fit: StackFit.expand, children: [
          body,
          if (selected && !asRow)
            Positioned(
              left: 8, top: 8,
              child: CircleAvatar(radius: 12, backgroundColor: p.s.primary, child: Icon(Icons.check, size: 16, color: p.s.onPrimary)),
            ),
        ]),
      ),
    );
    if (widget.pick == null) return card;
    return CallbackShortcuts(bindings: {
      const SingleActivator(LogicalKeyboardKey.enter): _read,
      const SingleActivator(LogicalKeyboardKey.numpadEnter): _read,
    }, child: card);
  }
}

/// [child] while [g] is in the library. Rebuilt only when that flips: the shelf changes for
/// many other reasons, and every card on screen has one of these.
class _InLibrary extends StatefulWidget {
  final Gallery g;
  final Widget child;
  const _InLibrary(this.g, {required this.child});
  @override
  State<_InLibrary> createState() => _InLibraryState();
}

class _InLibraryState extends State<_InLibrary> {
  final _shelf = app.shelf;
  late bool _in = _shelf.contains(widget.g);

  @override
  void initState() {
    super.initState();
    _shelf.addListener(_check);
  }

  @override
  void didUpdateWidget(_InLibrary old) {
    super.didUpdateWidget(old);
    _in = _shelf.contains(widget.g);
  }

  @override
  void dispose() {
    _shelf.removeListener(_check);
    super.dispose();
  }

  void _check() {
    if (_shelf.contains(widget.g) != _in) setState(() => _in = !_in);
  }

  @override
  Widget build(BuildContext context) => _in ? widget.child : const SizedBox.shrink();
}

/// Shared by every listing; follows the grid settings.
class GalleryGrid extends StatefulWidget {
  final int count;
  final Widget Function(int) item;
  final Widget? footer;
  final ScrollController? controller;
  final Widget? header; // scrolls with the covers (the toolbar on touch)

  /// Between the header and the covers.
  final List<Widget> top;

  /// After everything else, a sliver.
  final Widget? end;

  final ScrollPhysics? physics;

  /// A list with rows this tall instead of covers side by side.
  final double? rowHeight;
  const GalleryGrid(this.count, this.item, {super.key, this.footer, this.controller, this.header, this.top = const [], this.end, this.physics, this.rowHeight});
  @override
  State<GalleryGrid> createState() => _GalleryGridState();
}

class _GalleryGridState extends State<GalleryGrid> {
  late final _own = ScrollController();

  ScrollController get _scroll => widget.controller ?? _own;

  @override
  void initState() {
    super.initState();
    nav.topSignal.addListener(_toTop);
  }

  @override
  void dispose() {
    nav.topSignal.removeListener(_toTop);
    _own.dispose();
    super.dispose();
  }

  void _toTop() {
    if (!TickerMode.valuesOf(context).enabled || !(ModalRoute.of(context)?.isCurrent ?? true) || !_scroll.hasClients) return;
    Motion.scroll(_scroll, 0);
  }

  @override
  Widget build(BuildContext context) {
    final s = app.settings, gap = s.d('grid.gap') + (isDesktop(context) ? 4 : 0), w = coverWidth(context);
    final layout = GridLayout.of(context), list = layout == 'list';
    final edge = isDesktop(context) ? 24.0 : gap.clamp(2.0, 32.0);
    return Listener(
      onPointerSignal: (e) {
        if (e is PointerScrollEvent && HardwareKeyboard.instance.isControlPressed) {
          GestureBinding.instance.pointerSignalResolver.register(e, (_) => zoomGrid(context, e.scrollDelta.dy < 0 ? 1 : -1));
        }
      },
      child: CustomScrollView(
        controller: _scroll,
        // Ctrl + wheel resizes covers instead of scrolling.
        physics: _NoCtrlScroll(parent: widget.physics),
        slivers: [
          if (widget.header != null) SliverToBoxAdapter(child: widget.header),
          ...widget.top,
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: edge, vertical: widget.rowHeight != null ? 8 : isDesktop(context) ? 16 : edge),
            sliver: widget.rowHeight != null ? SliverFixedExtentList.builder(itemExtent: widget.rowHeight!, itemCount: widget.count, itemBuilder: (_, i) => widget.item(i)) : SliverWidthBuilder(builder: (c, width) {
              final cols = list ? (width / 720).floor().clamp(1, 6) : ((width + gap) / (w + gap)).round().clamp(1, 40);
              final cell = (width - gap * (cols - 1)) / cols;
              return SliverGrid.builder(
                gridDelegate: CoverGridDelegate.of(
                  context,
                  count: widget.count,
                  columns: cols,
                  gap: gap,
                  height: list ? w / s.d('grid.aspect') * .72 : GridLayout.heightOf(context, layout, cell),
                ),
                itemCount: widget.count,
                itemBuilder: (_, i) => widget.item(i),
              );
            }),
          ),
          if (widget.footer != null) SliverToBoxAdapter(child: widget.footer),
          SliverToBoxAdapter(child: SizedBox(height: BarRoom.of(context))),
          ?widget.end,
        ],
      ),
    );
  }
}

class _NoCtrlScroll extends AlwaysScrollableScrollPhysics {
  const _NoCtrlScroll({super.parent});
  @override
  _NoCtrlScroll applyTo(ScrollPhysics? ancestor) => _NoCtrlScroll(parent: buildParent(ancestor));
  @override
  bool shouldAcceptUserOffset(ScrollMetrics position) =>
      !HardwareKeyboard.instance.isControlPressed && super.shouldAcceptUserOffset(position);
}

/// "12 ch": saved chapters in the library, else what the source lists.
String _chapterCount(Gallery g) {
  final n = app.library.byKey[g.key]?.chapters.length ??
      (g.chapters.isEmpty ? app.summaries.chaptersIn(g.seriesKey) : null) ??
      g.chapters.length;
  return n == 0 ? tr('Series') : tr('{n} ch', {'n': n});
}
