import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/blacklist.dart';
import '../core/catalogue.dart';
import '../core/compare_session.dart';
import '../core/copies.dart';
import '../core/copy_finder.dart';
import '../core/l10n.dart';
import '../core/library.dart' show LibraryItem;
import '../core/models.dart';
import '../core/search_session.dart';
import '../core/settings.dart' show Settings;
import '../core/versions.dart';
import '../core/work.dart';
import 'beside.dart';
import 'best_versions.dart';
import 'catalogue_screen.dart';
import 'catalogue_title_screen.dart';
import 'chapter_filter_sheet.dart' show languageName;
import 'chapters.dart';
import 'detail_screen.dart' show TagChip;
import 'feed.dart' show checkSourceOf, openCheckButton;
import 'gallery_card.dart';
import 'doubt_notice.dart';
import 'kit/kit.dart';
import 'shelf_ui.dart';
import 'title_page.dart' show CoverTheme, urlCover;
import 'tokens.dart';
import 'widgets.dart';

/// A page of Browse or Search with the title picked in its list beside it, on a window with room
/// for both. A page with several lists says which one is [view]ed; each is in a [PickList] and
/// keeps its own title.
class BrowseBeside extends StatefulWidget {
  const BrowseBeside({super.key, this.view = 0, this.on = true, this.where = 'browse', this.instead, this.onPicked, required this.builder});
  final Object view;

  /// Which filter setting applies, as for [Settings.verdict].
  final String where;

  /// Whether there are titles to pick.
  final bool on;

  /// In the title's place.
  final Widget? instead;

  /// The user picked one, or clicked it again.
  final VoidCallback? onPicked;

  /// Given whether titles show beside it, and its own width.
  final Widget Function(BuildContext context, bool beside, double width) builder;
  @override
  State<BrowseBeside> createState() => _BrowseBesideState();
}

class _BrowseBesideState extends State<BrowseBeside> {
  final _picks = <Object, Pick>{};
  late final CopyFinder _finder = CopyFinder(app.copies, away: app.persist);

  Pick of(Object view) => _picks[view] ??= _made();

  Pick _made() {
    final p = Pick();
    return p..addListener(() => p.asked ? widget.onPicked?.call() : null);
  }

  @override
  void dispose() {
    for (final p in _picks.values) {
      p.dispose();
    }
    _finder.dispose();
    super.dispose();
  }

  Picked? _shown(BuildContext context, Pick pick) => switch (pick.item) {
        final Gallery g => _gallery(g, pick, panel: _PickedGallery(g, where: widget.where, pick: pick, key: ValueKey(g.key))),
        final CatalogueTitle t => Picked(
            key: t.key,
            cover: (width) => _catalogueCover(t, width),
            panel: CoverTheme(
              key: ValueKey(t.key),
              colors: t.cover.isEmpty ? null : (t.key, AppImage.url(t.coverAt(360))),
              child: _PickedCatalogue(t, pick: pick, finder: _finder),
            )),
        final FoundIn f => _gallery(f.shown?.head ?? f.gallery, pick, panel: _PickedFound(f, pick: pick, key: ValueKey((f.session, f.gallery.key)))),
        _ => null,
      };

  static Picked _gallery(Gallery g, Pick pick, {required Widget panel}) {
    final item = app.library.byKey[g.key];
    return Picked(
      key: g.key,
      cover: (width) => GalleryCover(g, item: item, width: width),
      panel: CoverTheme(
          key: panel.key,
          colors: (coverKey(g, item), item == null && g.thumb.isNotEmpty ? AppImage.url(g.thumb, source: g.source) : null),
          child: panel),
    );
  }

  @override
  Widget build(BuildContext context) => WidthBuilder(
        builder: (context, width) => Watch(
          on: [app.settings.part('browse.panel'), app.settings.part('ui.layout')],
          builder: (context, _) {
            final on = widget.on && isDesktop(context) && Beside.fits(width) && app.settings.b('browse.panel');
            final pick = of(widget.view);
            return Beside(
              on: on,
              follow: pick,
              shown: (context) => _shown(context, pick),
              instead: widget.instead,
              child: _Picks(
                state: this,
                on: on,
                child: PickList(
                  view: widget.view,
                  child: Builder(builder: (context) => widget.builder(context, on, on ? width - Beside.panelOf(width) : width)),
                ),
              ),
            );
          },
        ),
      );
}

class _Picks extends InheritedWidget {
  const _Picks({required this.state, required this.on, required super.child});
  final _BrowseBesideState state;
  final bool on;
  @override
  bool updateShouldNotify(_Picks old) => old.on != on || old.state != state;
}

/// One of a [BrowseBeside] page's lists.
class PickList extends StatelessWidget {
  const PickList({super.key, required this.view, required this.child});
  final Object view;
  final Widget child;

  /// Where a list tells what's picked; null where a click opens the title.
  static Pick? of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<_PickScope>()?.pick;

  @override
  Widget build(BuildContext context) {
    final picks = context.dependOnInheritedWidgetOfExactType<_Picks>();
    return _PickScope(pick: picks == null || !picks.on ? null : picks.state.of(view), child: child);
  }
}

class _PickScope extends InheritedWidget {
  const _PickScope({required this.pick, required super.child});
  final Pick? pick;
  @override
  bool updateShouldNotify(_PickScope old) => old.pick != pick;
}

/// A title of an all-sources search, picked: [gallery] is the copy it had as its best then.
class FoundIn {
  const FoundIn(this.session, this.key, this.gallery);
  final SearchSession session;
  final String key;
  final Gallery gallery;

  /// As it is now; its key changes as other copies join it.
  FoundTitle? get shown => session.title(key) ?? session.titleWith(gallery);
}

Widget _catalogueCover(CatalogueTitle t, double width) => LayoutBuilder(
    builder: (context, box) => urlCover(t.coverAt)(
        context, Size(box.maxWidth.isFinite ? box.maxWidth : width, box.maxHeight.isFinite ? box.maxHeight : width * 1.45), BoxFit.cover));

const _edge = 20.0;

Widget _padded(Widget child, {double top = 8, double bottom = 8}) =>
    SliverToBoxAdapter(child: Padding(padding: EdgeInsets.fromLTRB(_edge, top, _edge, bottom), child: child));

Widget _heading(BuildContext context, String text, {Widget? side}) => Padding(
      padding: const EdgeInsets.fromLTRB(_edge, 8, 12, 4),
      child: Row(children: [
        Expanded(child: Text(text, style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600))),
        ?side,
      ]),
    );

Widget _synopsis(BuildContext context, String text) =>
    _padded(FoldText(text, limit: app.settings.d('detail.aboutLength').round(), style: Theme.of(context).textTheme.bodyMedium?.copyWith(height: 1.5)));

Widget _tags(Gallery g) {
  final tags = [for (final t in g.tags) if (t.ns != 'language') t];
  return tags.isEmpty
      ? const SliverToBoxAdapter()
      : _padded(FoldChips(rows: app.settings.d('detail.tagRows').round(), groups: [
          ChipGroup(count: tags.length, width: (context, i) => SmallChip.widthOf(context, tags[i].name), chip: (i) => TagChip(tags[i], g.source)),
        ]));
}

List<String> _by(Gallery g) => g.tagsIn('artist').isNotEmpty ? g.tagsIn('artist') : g.tagsIn('author');

/// Reads on in [g], or adds it to the library first.
Widget _mainButton(BuildContext context, Gallery g, LibraryItem? item) => ListenableBuilder(
      listenable: Listenable.merge([app.shelf, app.history]),
      builder: (context, _) => app.shelf.contains(g) || item != null
          ? PickedHead.button(Icons.play_arrow_rounded, _readLabel(g), canRead(g, item) ? () => unawaited(openReader(context, g, item: item)) : null)
          : PickedHead.button(Icons.bookmark_add_outlined, tr('Add to library'), () => unawaited(addToLibrary(context, [g]))),
    );

String _readLabel(Gallery g) => tr((g.isSeries ? app.history.lastReadIn(g.seriesKey) != null : (app.history.of(g)?.page ?? 0) > 0) ? 'Continue' : 'Read');

List<(String, VoidCallback?)> _buttons(BuildContext context, Gallery g, LibraryItem? item) => [
      if (!app.shelf.contains(g) && item == null) (tr('Read'), canRead(g, item) ? () => unawaited(openReader(context, g, item: item)) : null),
      if (app.sources.containsKey(g.source) && (item == null || g.isSeries)) (tr('Download'), () => queueDownloads(context, [g])),
      (tr('Details'), () => openDetail(context, g, item: item)),
    ];

/// The rest of a title its site only tells on its own page, asked for once the user picked it and
/// stayed on it a moment.
mixin AskingRest<T extends StatefulWidget> on State<T> {
  Gallery? _full;

  /// All that's known of it so far, once its site has answered.
  Gallery? get full => _full;
  Object? _error;
  var _loading = false;
  Stop? _stop;
  Timer? _soon;
  String? _of;

  void ask(Gallery g, {bool now = false}) {
    if (_of == g.key && !now) return;
    _give();
    _of = g.key;
    _full = null;
    _error = null;
    final src = app.sources[g.source];
    if (src == null) return;
    _soon = Timer(now ? Duration.zero : Delays.typing, () async {
      final stop = _stop = Stop();
      setState(() => _loading = true);
      try {
        final d = await app.series.get(src, g, stop: stop, within: Copies.keepFor, onPart: (first) {
          if (mounted && !stop.stopped) setState(() => _full = first);
        });
        if (mounted && !stop.stopped) {
          setState(() {
            _full = d;
            _loading = false;
          });
        }
      } catch (e) {
        if (mounted && !stop.stopped) {
          setState(() {
            _error = e;
            _loading = false;
          });
        }
      }
    });
  }

  void _give() {
    _soon?.cancel();
    _stop?.stop();
    _loading = false;
  }

  @override
  void dispose() {
    _give();
    super.dispose();
  }

  List<Widget> about(BuildContext context, Gallery g) {
    final full = _full ?? g, p = Palette(context);
    return [
      if (full.description.isNotEmpty) _synopsis(context, full.description),
      _tags(full),
      if (_loading && _full == null) const SliverToBoxAdapter(child: Padding(padding: EdgeInsets.all(20), child: Center(child: Spinner()))),
      if (_full != null && !_loading)
        if (app.shelf.doubtOf(g.seriesKey) case final d?)
          _padded(DoubtNotice(g, d, onRetry: () => ask(g, now: true), onBelieved: (now) {
            if (mounted && _of == g.key) setState(() => _full = now);
          })),
      if (_error case final e?)
        _padded(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('$e', maxLines: 4, overflow: TextOverflow.ellipsis, style: TextStyle(color: p.s.error)),
          const SizedBox(height: Gaps.min),
          if (checkSourceOf(e) case final id?) openCheckButton(id, () => ask(g, now: true)) else FilledButton.tonal(onPressed: () => ask(g, now: true), child: Text(tr('Retry'))),
        ])),
    ];
  }
}

/// One source's title: what its list says at once, then what its page adds.
class _PickedGallery extends StatefulWidget {
  const _PickedGallery(this.g, {super.key, required this.where, required this.pick});
  final Gallery g;
  final String where;
  final Pick pick;
  @override
  State<_PickedGallery> createState() => _PickedGalleryState();
}

class _PickedGalleryState extends State<_PickedGallery> with AskingRest {
  @override
  void initState() {
    super.initState();
    widget.pick.addListener(_check);
    _check();
  }

  @override
  void dispose() {
    widget.pick.removeListener(_check);
    super.dispose();
  }

  void _check() {
    if (widget.pick.asked && widget.pick.key == widget.g.key) ask(widget.g);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.shelf, app.library, app.settings]),
        builder: (context, _) {
          final g = widget.g, full = _full ?? g, item = app.library.byKey[g.key];
          final blurred = app.settings.verdict(g, widget.where).action == BlAction.blur && !widget.pick.revealed.contains(g.key);
          return PickedBody(
            head: PickedHead(
              cover: GalleryCover(g, item: item, width: PickedHead.coverWidth),
              name: displayTitle(g),
              blurred: blurred,
              by: _by(full),
              facts: [
                if (g.isSeries && full.chapters.isNotEmpty) plural(full.chapters.length, '1 chapter', '{n} chapters') else if (!g.isSeries && full.pages > 0) plural(full.pages, '1 page', '{n} pages'),
                app.sources[g.source]?.name ?? '',
              ],
              onCover: blurred ? () => widget.pick.reveal(g.key) : () => openDetail(context, g, item: item),
              onMenu: (at) => showGalleryMenu(context, g, at: at, item: item),
              main: _mainButton(context, full, item),
              buttons: _buttons(context, full, item),
            ),
            rest: blurred
                ? const []
                : [
                    ...about(context, g),
                    if (full.isSeries && full.chapters.isNotEmpty) SliverPadding(padding: const EdgeInsets.fromLTRB(12, 4, 8, 0), sliver: ChapterList(full)),
                    const SliverToBoxAdapter(child: SizedBox(height: 16)),
                  ],
          );
        },
      );
}

/// A title of an all-sources search: which sources have it, the best copy first, and what the one
/// chosen says of it.
class _PickedFound extends StatefulWidget {
  const _PickedFound(this.found, {super.key, required this.pick});
  final FoundIn found;
  final Pick pick;
  @override
  State<_PickedFound> createState() => _PickedFoundState();
}

class _PickedFoundState extends State<_PickedFound> with AskingRest {
  /// The language to read in, once the user picked one, and the copy to go on with, once they chose
  /// one in it.
  String? _language;
  Gallery? _chosen;

  BestRow? _rowOf(FoundTitle? t) => t?.rows.where((r) => r.language == _language).firstOrNull ?? t?.row;

  SearchSession get session => widget.found.session;

  @override
  void initState() {
    super.initState();
    widget.pick.addListener(_check);
    _check();
  }

  @override
  void dispose() {
    widget.pick.removeListener(_check);
    super.dispose();
  }

  void _check() {
    if (!widget.pick.asked) return;
    final t = widget.found.shown;
    if (t == null) return;
    session.compare(t);
    ask(_chosen ?? _rowOf(t)?.head ?? t.head);
  }

  @override
  Widget build(BuildContext context) => Watch(
        on: [
          session.part(SearchSession.titlesPart),
          session.part(SearchSession.titlePart(widget.found.shown?.key ?? widget.found.key)),
          app.shelf,
          app.library,
          for (final k in const [...Settings.filterParts, 'versions.', 'grid.', 'detail.']) app.settings.part(k),
        ],
        builder: (context, _) {
          final t = widget.found.shown, row = _rowOf(t);
          final g = _chosen ?? row?.head ?? t?.head ?? widget.found.gallery, full = _of == g.key ? _full ?? g : g, item = app.library.byKey[g.key];
          final blurred = app.settings.verdict(g, 'browse').action == BlAction.blur && !widget.pick.revealed.contains(g.key);
          // The best copy can change as the others come in.
          if (widget.pick.asked && _of != g.key) WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? _check() : null);
          final stats = row?.compared?.ranked.where((c) => c.$1.key == g.key).firstOrNull?.$2;
          final chapters = stats?.chapters ?? full.chapters.length;
          return PickedBody(
            head: PickedHead(
              cover: GalleryCover(g, item: item, width: PickedHead.coverWidth),
              name: displayTitle(g),
              blurred: blurred,
              by: _by(full),
              facts: [
                if (g.isSeries && chapters > 0) plural(chapters, '1 chapter', '{n} chapters') else if (!g.isSeries && full.pages > 0) plural(full.pages, '1 page', '{n} pages'),
                app.sources[g.source]?.name ?? '',
              ],
              onCover: blurred ? () => widget.pick.reveal(g.key) : () => openDetail(context, g, item: item),
              onMenu: (at) => showGalleryMenu(context, g, at: at, item: item),
              main: _mainButton(context, full, item),
              buttons: _buttons(context, full, item),
            ),
            rest: blurred
                ? const []
                : [
                    if (t != null && t.copies.length > 1)
                      SliverToBoxAdapter(
                        child: CopyChoice(
                          copies: [
                            for (final (c, s) in row?.compared?.ranked ?? const <(Gallery, VersionStats)>[]) (gallery: c, stats: s, waiting: false),
                            if (row?.compared != null) ...row!.others.where((o) => o.stats == null) else for (final c in row?.copies ?? t.copies) (gallery: c, stats: null, waiting: widget.pick.asked),
                          ],
                          best: row?.compared?.ranked.firstOrNull?.$1,
                          used: g,
                          languages: [if (t.rows.length > 1) for (final r in t.rows) (r.language, r.copies.length)],
                          language: row?.language ?? '',
                          onLanguage: (l) => setState(() {
                            _language = l;
                            _chosen = null;
                            _check();
                          }),
                          mine: t.copies.where(app.shelf.contains).firstOrNull,
                          onUse: (c) => setState(() {
                            _chosen = c;
                            ask(c);
                          }),
                          menu: row == null ? null : (c) => copyMenu(context, c, row.whole),
                        ),
                      ),
                    ...about(context, g),
                    const SliverToBoxAdapter(child: SizedBox(height: 16)),
                  ],
          );
        },
      );
}

/// Which sources have a title, the best copy first, each with a way to go on with it instead.
class CopyChoice extends StatelessWidget {
  const CopyChoice(
      {super.key, required this.copies, required this.best, required this.used, required this.onUse, this.languages = const [], this.language = '', this.onLanguage, this.mine, this.menu});
  final List<OtherCopy> copies;
  final Gallery? best, used;
  final void Function(Gallery) onUse;

  /// Each language with copies and how many, when there's more than one; [copies] are [language]'s.
  final List<(String, int)> languages;
  final String language;
  final void Function(String)? onLanguage;

  /// The copy in the library, which Compare sources can move to another.
  final Gallery? mine;
  final List<MenuAct> Function(Gallery)? menu;

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), text = Theme.of(context).textTheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(_edge, 8, 12, 4),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr('Best versions'), style: text.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
              Text(plural(copies.length, '1 source', '{n} sources'), style: RowText.help(context)),
            ]),
          ),
          const BestBy(),
        ]),
      ),
      if (languages.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(_edge, 0, _edge, 8),
          child: FoldChips(rows: 2, groups: [
            ChipGroup(
              count: languages.length,
              width: (context, i) => SmallChip.widthOf(context, _label(languages[i])),
              chip: (i) {
                final on = languages[i].$1 == language;
                return Semantics(
                  selected: on,
                  child: SmallChip(_label(languages[i]),
                      color: on ? p.s.primaryContainer : null, textColor: on ? p.s.onPrimaryContainer : null, onTap: () => onLanguage?.call(languages[i].$1)),
                );
              },
            ),
          ]),
        ),
      for (final c in copies)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 1),
          child: Material(
            color: c.gallery.key == used?.key ? p.s.onSurface.withValues(alpha: .08) : Colors.transparent,
            borderRadius: BorderRadius.circular(Radii.sm),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => openDetail(context, c.gallery),
              onSecondaryTapUp: menu == null ? null : (d) => showActions(context, menu!(c.gallery), at: d.globalPosition),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 52),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
                  child: KeepWords(
                    need: SourceName.need(context, c.gallery.source),
                    main: c.stats == null
                        ? SourceName(c.gallery.source, note: c.waiting ? tr('Loading…') : tr('Couldn\'t compare'))
                        : CopyInfo(c.gallery.source, c.stats!, language: languages.isEmpty),
                    side: c.gallery.key == used?.key
                        ? Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            child: Text(c.gallery.key == best?.key ? tr('Best') : tr('Chosen'), style: RowText.help(context)))
                        : TextButton(onPressed: () => onUse(c.gallery), child: Text(tr('Use this'))),
                  ),
                ),
              ),
            ),
          ),
        ),
      if (mine case final g?)
        Padding(
          padding: const EdgeInsets.fromLTRB(_edge, 8, _edge, 0),
          child: FilledButton.tonalIcon(icon: const Icon(Icons.compare_arrows, size: 18), label: Text(tr('Compare sources')), onPressed: () => openVersions(context, g)),
        ),
      const SizedBox(height: Gaps.min),
    ]);
  }

  static String _label((String, int) l) => '${languageName(l.$1)}  ${l.$2}';
}

/// A title of the catalogue: what the catalogue says of it, titles like it once it's picked, and
/// its copies on the user's sources once one is needed.
class _PickedCatalogue extends StatefulWidget {
  const _PickedCatalogue(this.t, {required this.pick, required this.finder});
  final CatalogueTitle t;
  final Pick pick;
  final CopyFinder finder;
  @override
  State<_PickedCatalogue> createState() => _PickedCatalogueState();
}

class _PickedCatalogueState extends State<_PickedCatalogue> {
  final _stop = Stop();
  Timer? _soon;
  List<CatalogueTitle>? _similar;

  /// What was asked for while its copies are looked for.
  String? _doing;

  CatalogueTitle get t => widget.t;
  CopyFinder get finder => widget.finder;

  @override
  void initState() {
    super.initState();
    widget.pick.addListener(_check);
    _check();
  }

  @override
  void dispose() {
    widget.pick.removeListener(_check);
    _soon?.cancel();
    _stop.stop();
    super.dispose();
  }

  void _check() {
    if (!widget.pick.asked || _soon != null) return;
    _soon = Timer(Delays.typing, () async {
      try {
        final l = await app.catalogue.similar(t.id, stop: _stop);
        if (mounted) setState(() => _similar = l);
      } catch (_) {
        // The panel is whole without them, and its page says why there are none.
      }
    });
  }

  /// The language to show copies in, once the user picked one.
  String? _language;

  Widget _copies(CompareSession s, Compared c, bool looking) {
    final by = <String, List<(Gallery, VersionStats)>>{};
    if (app.settings.b('versions.byLanguage')) {
      for (final x in c.ranked) {
        (by[x.$2.language] ??= []).add(x);
      }
    }
    final split = by.length > 1, used = looking ? null : finder.best(t.key);
    final language = !split
        ? ''
        : by.containsKey(_language)
            ? _language!
            : c.ranked.firstWhere((x) => x.$1.key == used?.key, orElse: () => c.ranked.first).$2.language;
    final ranked = split ? by[language]! : c.ranked;
    return CopyChoice(
      copies: [
        for (final (g, st) in ranked) (gallery: g, stats: st, waiting: false),
        for (final g in c.failed) (gallery: g, stats: null, waiting: false),
        for (final g in c.waiting) (gallery: g, stats: null, waiting: true),
      ],
      best: ranked.firstOrNull?.$1,
      used: used,
      languages: [if (split) for (final MapEntry(key: l, value: x) in by.entries) (l, x.length)],
      language: language,
      onLanguage: (l) {
        setState(() => _language = l);
        finder.use(t.key, by[l]!.first.$1);
      },
      onUse: (g) => finder.use(t.key, g),
    );
  }

  /// Adding goes on if another title is picked meanwhile; reading doesn't.
  Future<void> _go(String doing) async {
    final page = Navigator.of(context).context, name = catalogueName(t);
    setState(() => _doing = doing);
    final g = await finder.copyOf(t);
    if (mounted) setState(() => _doing = null);
    if (g == null) {
      if (page.mounted && (mounted || doing == 'add')) toast(page, tr('None of your sources has “{title}”', {'title': name}));
      return;
    }
    if (doing == 'read') {
      if (mounted) unawaited(openReader(context, g));
    } else if (page.mounted) {
      g.catalogue = t.key;
      await addToLibrary(page, [g]);
    }
  }

  @override
  Widget build(BuildContext context) => Watch(
        on: [app.shelf, app.history, app.library, finder, for (final k in const [...Settings.filterParts, 'catalogue.names', 'grid.', 'detail.']) app.settings.part(k)],
        builder: (context, _) {
          final mine = app.shelf.fromCatalogue(t.key), item = mine == null ? null : app.library.byKey[mine.key];
          final blurred = app.settings.verdict(t.gallery, 'browse').action == BlAction.blur && !widget.pick.revealed.contains(t.key);
          final looking = finder.looking(t.key), n = int.tryParse(t.chapters) ?? 0;
          final people = [...t.authors, for (final a in t.artists) if (!t.authors.contains(a)) a];
          final chips = [
            for (final g in t.genres) (genreName(g), CatalogueQuery(sort: CatalogueSort.popular, genres: {g})),
            for (final x in t.tags) (x, CatalogueQuery(sort: CatalogueSort.popular, tags: {x})),
          ];
          VoidCallback? go(String doing) => app.sources.isEmpty || _doing != null ? null : () => unawaited(_go(doing));
          return PickedBody(
            head: PickedHead(
              cover: _catalogueCover(t, PickedHead.coverWidth),
              name: catalogueName(t),
              blurred: blurred,
              by: people,
              facts: [
                if (n > 0) plural(n, '1 chapter', '{n} chapters'),
                [if (t.rating case final r?) '★ ${(r / 20).toStringAsFixed(1)}', if (t.status.isNotEmpty) statusName(t.status)].join(' · '),
                [if (t.type.isNotEmpty) typeName(t.type), if (t.year case final y?) '$y'].join(' · '),
              ],
              onCover: blurred ? () => widget.pick.reveal(t.key) : () => openCatalogueTitle(context, t),
              main: mine != null
                  ? PickedHead.button(Icons.play_arrow_rounded, _readLabel(mine), canRead(mine, item) ? () => unawaited(openReader(context, mine, item: item)) : null)
                  : PickedHead.button(Icons.bookmark_add_outlined, looking ? tr('Finding copies…') : tr('Add to library'), go('add'),
                      busy: looking ? const Spinner(size: 18) : null),
              buttons: [
                if (mine == null) (tr('Read'), go('read')) else (tr('Categories'), () => changeCategories(context, [mine])),
                (tr('Details'), () => openCatalogueTitle(context, t)),
              ],
            ),
            rest: blurred
                ? const []
                : [
                    if (app.sources.isEmpty) _padded(Text(tr('Install an extension to read it.'), style: RowText.help(context))),
                    if (finder.of(t.key) case final s?)
                      SliverToBoxAdapter(
                        child: ListenableBuilder(
                          listenable: s,
                          builder: (context, _) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                            if (s.compared case final c?) _copies(s, c, looking),
                            if (s.searching)
                              Padding(
                                padding: const EdgeInsets.fromLTRB(_edge, 4, _edge, 12),
                                child: Row(children: [
                                  const Spinner(size: 14),
                                  const SizedBox(width: Gaps.min),
                                  Flexible(child: Text(tr('Searching {n} sources…', {'n': s.left}), style: RowText.help(context))),
                                ]),
                              )
                            else if (s.group == null)
                              Padding(
                                  padding: const EdgeInsets.fromLTRB(_edge, 4, _edge, 12),
                                  child: Text(tr('None of your sources has it'), style: RowText.help(context))),
                          ]),
                        ),
                      ),
                    if (t.description.isNotEmpty) _synopsis(context, t.description),
                    if (chips.isNotEmpty)
                      _padded(FoldChips(rows: app.settings.d('detail.tagRows').round(), groups: [
                        ChipGroup(
                          count: chips.length,
                          width: (context, i) => SmallChip.widthOf(context, chips[i].$1),
                          chip: (i) => SmallChip(chips[i].$1,
                              onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => CatalogueQueryScreen(chips[i].$2)))),
                        ),
                      ])),
                    if (_similar case final l? when l.isNotEmpty) ...[
                      SliverToBoxAdapter(child: _heading(context, tr('Similar'))),
                      _padded(_SimilarCovers(l, pick: widget.pick)),
                    ],
                    const SliverToBoxAdapter(child: SizedBox(height: 16)),
                  ],
          );
        },
      );
}

/// A few covers side by side; a click shows that title instead.
class _SimilarCovers extends StatelessWidget {
  const _SimilarCovers(this.titles, {required this.pick});
  final List<CatalogueTitle> titles;
  final Pick pick;
  static const _across = 4;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final w = (box.maxWidth - Gaps.min * (_across - 1)) / _across;
        final shown = [
          for (final t in titles)
            if (app.settings.verdict(t.gallery, 'browse').action case final a when a != BlAction.hide) (t, a == BlAction.blur),
        ].take(_across * 2);
        return Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: [
          for (final (t, blurred) in shown)
            Tooltip(
              message: blurred ? tr('Blurred by your filters') : catalogueName(t),
              waitDuration: Delays.coverTooltip,
              child: SizedBox(
                width: w,
                height: w / app.settings.d('grid.aspect'),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(Radii.sm),
                  child: Stack(fit: StackFit.expand, children: [
                    blurred ? blurredCover(_catalogueCover(t, w)) : _catalogueCover(t, w),
                    Semantics(
                      button: true,
                      label: blurred ? tr('Blurred by your filters') : catalogueName(t),
                      child: Material(type: MaterialType.transparency, child: InkWell(onTap: () => pick.show(t.key, t))),
                    ),
                  ]),
                ),
              ),
            ),
        ]);
      });
}
