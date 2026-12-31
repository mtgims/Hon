import 'dart:async';
import 'dart:io' show FileSystemException;
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/library.dart';
import '../core/models.dart';
import '../core/query.dart';
import '../core/shelf.dart';
import '../core/store.dart' show inSlices;
import '../core/l10n.dart';
import '../core/telemetry.dart';
import 'beside.dart';
import 'kit/kit.dart';
import 'library_folder.dart';
import 'library_top.dart';
import 'move_screen.dart';
import 'downloads_screen.dart';
import 'empty_library.dart';
import 'gallery_card.dart';
import 'import_screen.dart';
import 'settings_screen.dart';
import 'shelf_ui.dart';
import 'tokens.dart';
import 'widgets.dart';
import 'navigation.dart';

List<ShelfCategory> libraryTabs() => [app.shelf.all, ...app.shelf.categories];

/// Ignoring its filters.
int categoryCount(ShelfCategory c) =>
    c.id == Shelf.allId ? libraryCount(app.shelf) : app.shelf.entries.values.where((e) => e.categories.contains(c.id)).length;

/// With its count when the user wants counts.
String tabLabel(ShelfCategory c) => app.settings.b('lib.tabCounts') ? '${c.name}  ${categoryCount(c)}' : c.name;

void openCategories(BuildContext context) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const CategoriesScreen()));

ShelfCategory shownCategory() {
  final tabs = libraryTabs();
  return tabs.firstWhere((c) => c.id == nav.libraryTab.value, orElse: () => tabs.first);
}

Map<String, String> get librarySorts => {'added': tr('Recently added'), 'read': tr('Last read'), 'title': tr('Title'), 'artist': tr('Artist'), 'source': tr('Source'), 'unread': tr('Most unread')};

List<MenuAct> categoryActions(BuildContext context, ShelfCategory c) {
  final cats = app.shelf.categories, i = cats.indexOf(c);
  return [
    MenuAct.header(c.name),
    if (c.id != Shelf.allId) ...[
      MenuAct(tr('Rename…'), () => renameCategory(context, c), icon: Icons.edit_outlined),
      MenuAct(tr('Move left'), i == 0 ? null : () => app.shelf.moveCategory(i, i - 1), icon: Icons.arrow_back),
      MenuAct(tr('Move right'), i == cats.length - 1 ? null : () => app.shelf.moveCategory(i, i + 1), icon: Icons.arrow_forward),
    ],
    const MenuAct.divider(),
    MenuAct(tr('Check for new chapters'), () {
      c.check = !c.check;
      app.shelf.categoryChanged(c);
    }, icon: Icons.new_releases_outlined, checked: c.check),
    MenuAct(tr('Download new chapters'), () {
      c.autoDownload = !c.autoDownload;
      app.shelf.categoryChanged(c);
    }, icon: Icons.download_outlined, checked: c.autoDownload),
    if (favoriteSources().isNotEmpty) MenuAct(tr('Import favorites…'), () => importFavoritesDialog(context, into: c), icon: Icons.favorite_outline),
    const MenuAct.divider(),
    MenuAct(tr('New category…'), () => newCategory(context), icon: Icons.add),
    MenuAct(tr('Edit categories'), () => openCategories(context), icon: Icons.tune),
    if (c.id != Shelf.allId) ...[
      const MenuAct.divider(),
      MenuAct(tr('Delete…'), () => deleteCategory(context, c), icon: Icons.delete_outline, danger: true),
    ],
  ];
}

class LibraryScreen extends StatefulWidget {
  /// Downloads › Saved, whose switch goes where the category tabs would.
  final bool saved;
  const LibraryScreen({super.key, this.saved = false});
  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  String query = '';
  bool searching = false;
  final selection = Selection();
  final _header = GlobalKey(), _icon = GlobalKey(), _search = FocusNode(), _text = TextEditingController();

  final _swipe = CategorySwipe(), _categories = GlobalKey<_SwipeCategoriesState>();
  final _scroll = ScrollController();
  final _behind = CoversBehind();
  late final _pick = Pick(onClick: () => _showOptions(false));

  /// Filter, sort and display beside the list, in the picked title's place.
  bool _options = false, _onScreen = false;

  /// How each category's covers were drawn before it became a list, to go back to.
  final _covers = <String, String>{};

  // Each category's, kept until anything they come from changes, so a build per scroll frame
  // or a swipe doesn't merge and sort the whole library again.
  final _cached = <String, (Object, List<LibraryRow>)>{};
  final _found = <String, (List<LibraryRow>, String, List<LibraryRow>)>{};
  List<LibraryRow> _rows = const [];

  @override
  void initState() {
    super.initState();
    nav.escapes.add(_escape);
  }

  @override
  void dispose() {
    nav.escapes.remove(_escape);
    selection.dispose();
    _swipe.dispose();
    _pick.dispose();
    _scroll.dispose();
    _behind.dispose();
    _search.dispose();
    _text.dispose();
    super.dispose();
  }

  void _showOptions(bool on) => on == _options ? null : setState(() => _options = on);

  bool _escape() {
    if (!mounted || !_options || !_onScreen || !isDesktop(context) || !(ModalRoute.of(context)?.isCurrent ?? true)) return false;
    _showOptions(false);
    return true;
  }

  // The same card widget while nothing it shows changed, so Flutter skips it when typing in search.
  // Kept by gallery: the rows' titles are made again whenever the rows are.
  final _cards = Expando<(Object, GalleryCard)>();
  GalleryCard _card(LibraryRow r, bool saved, {bool beside = false, LibraryColumns? columns}) {
    final t = r.title, stamp = (app.settings.generation, app.library.generation, (r.unread, r.summary?.done, r.summary?.total), saved, t.item, t.key, beside, columns?.width, columns == null ? null : app.history.lastReadIn(t.key));
    if (_cards[t.gallery] case (final at, final card) when at == stamp) return card;
    final card = GalleryCard(t.gallery,
        key: ValueKey(t.key), where: 'library', markKept: saved, item: t.item, summary: r.summary, selection: selection,
        pick: beside ? _pick : null, row: columns == null ? null : (context, cover, name) => columns.row(context, r, cover, name));
    _cards[t.gallery] = (stamp, card);
    return card;
  }

  List<LibraryRow> _allRows(ShelfCategory c) {
    final key = app.libraryRows.keyOf(c);
    final List<LibraryRow> all;
    if (_cached[c.id] case (final at, final rows) when at == key) {
      all = rows;
    } else {
      all = Telemetry.time('rows', () => app.libraryRows.rows(c, ''), () => {'unread': app.libraryRows.unreadCounted});
      _cached[c.id] = (key, all);
    }
    return all;
  }

  List<LibraryRow> _rowsFor(ShelfCategory c) {
    final all = _allRows(c);
    if (query.isEmpty) return all;
    // Typing only narrows the sorted rows down.
    if (_found[c.id] case (final at, final q, final rows) when identical(at, all) && q == query) return rows;
    final rows = [for (final r in all) if (matchesLocal(r.title.gallery, query)) r];
    _found[c.id] = (all, query, rows);
    return rows;
  }

  List<Gallery> _picked() => [for (final r in _rows) if (selection.keys.contains(r.title.gallery.key)) r.title.gallery];

  Future<void> _deletePicked() async {
    final l = [for (final r in _rows) if (selection.keys.contains(r.title.gallery.key) && !(r.title.item?.linked ?? false)) ?r.title.item];
    if (l.isEmpty) return;
    if (!await confirm(context, tr('Delete {n} from disk?', {'n': l.length}), tr('Reading positions stay.'), ok: tr('Delete'), danger: true)) return;
    selection.clear();
    if (mounted) deleteNow(context, l);
  }

  void _sort(ShelfCategory c, String by) {
    c.sort = by;
    app.shelf.categoryChanged(c);
  }

  void _switchView(ShelfCategory c, bool asList) {
    if (!asList) _covers[c.id] = c.display;
    c.display = !asList ? 'list' : _covers[c.id] ?? (app.settings.s('grid.layout') == 'list' ? 'overlay' : '');
    app.shelf.categoryChanged(c);
  }

  /// The search field and the order, in the bar of a window with room for them.
  List<Widget> _tools(BuildContext context, ShelfCategory c, String label, double bar, double others) {
    final sorts = librarySorts, sort = sorts[c.sort] ?? '';
    // [others]: the buttons after these.
    final room = bar - others - Gaps.min;
    final named = room - measureText(context, sort, Theme.of(context).textTheme.labelLarge).width - 76, least = measureText(context, label, Theme.of(context).textTheme.bodyLarge).width + 72, fits = named >= least;
    return [
      SizedBox(
        width: (fits ? named : math.min(room - 48, least + 40)).clamp(120.0, 260.0),
        child: SearchBox(label,
            controller: _text,
            focus: _search,
            onChanged: (v) => setState(() => query = v),
            suffix: query.isEmpty
                ? null
                : IconButton(
                    tooltip: tr('Clear'),
                    icon: const Icon(Icons.close, size: 16),
                    onPressed: () {
                      _text.clear();
                      setState(() => query = '');
                    })),
      ),
      const SizedBox(width: Gaps.min),
      MenuButton(Icons.sort, fits ? tr('Sort') : '${tr('Sort')}: $sort', label: fits ? sort : null,
          () => [for (final e in sorts.entries) MenuAct(e.value, () => _sort(c, e.key), checked: c.sort == e.key)]),
    ];
  }

  void _openSearch() => setState(() => searching = true);

  /// What [c]'s big covers show, whatever is searched for: nothing in Downloads.
  List<LibraryRow> _reading(ShelfCategory c) => widget.saved ? const [] : app.readingNow.of(_allRows(c));

  /// The list's size without the keyboard, which covers the page for a moment and changes nothing on it.
  Size? _room;
  Size _roomOf(BuildContext context, Size box) {
    if (_room case final last? when last.width == box.width && View.of(context).viewInsets.bottom > 0) return last;
    return _room = box;
  }

  /// [c]'s top titles, shown beside the list while swiping.
  Widget _peek(ShelfCategory c, Size room) {
    final rows = _rowsFor(c);
    return IgnorePointer(
      child: GridLayout(
        layout: c.display,
        child: rows.isEmpty
            ? EmptyState(Icons.collections_bookmark_outlined, tr('Nothing in {category} yet', {'category': c.name}))
            : LibraryTop(category: c.id, books: _reading(c), hidden: searching, room: room, grid: (top, end, physics) => GalleryGrid(
                rows.length,
                (i) => GalleryCard(rows[i].title.gallery, key: ValueKey(rows[i].title.key), where: 'library', item: rows[i].title.item, summary: rows[i].summary),
                header: SizedBox(height: (_header.currentContext?.findRenderObject() as RenderBox?)?.size.height ?? 0),
                top: top,
                end: end,
                physics: physics)),
      ),
    );
  }

  /// And says how it went.
  Future<void> _checkNow(ShelfCategory c) async {
    final series = app.shelf.entries.values
        .where((e) => e.gallery.isSeries && app.sources.containsKey(e.gallery.source) && (c.id == Shelf.allId ? app.shelf.checks(e) : e.categories.contains(c.id)))
        .length;
    if (series == 0) {
      toast(context, c.id == Shelf.allId ? tr('No series in the library are checked for new chapters') : tr('No series in {category} to check', {'category': c.name}));
      return;
    }
    toast(context, plural(series, 'Checking 1 series for new chapters…', 'Checking {n} series for new chapters…'));
    final n = await app.checkUpdates(only: c);
    if (!mounted) return;
    // Replace "Checking…" right away, even when the check was instant.
    ScaffoldMessenger.of(context).removeCurrentSnackBar();
    toast(
        context,
        switch (n) {
          null => tr('Already checking for new chapters'),
          _ when app.shelf.unanswered => tr('No source answered'),
          0 => tr('No new chapters'),
          _ => plural(n, '1 new chapter', '{n} new chapters'),
        },
        action: (n ?? 0) > 0 ? (tr('Show'), () => nav.go('updates')) : null);
  }

  @override
  Widget build(BuildContext context) {
    _onScreen = TickerMode.valuesOf(context).enabled;
    return WidthBuilder(builder: (context, width) => _build(context, width, isDesktop(context) && Beside.fits(width)));
  }

  Widget _build(BuildContext context, double width, bool roomy) => ListenableBuilder(
        listenable: Listenable.merge([app.library, app.shelf, app.shelf.categorySettings, app.settings, app.history, app.summaries, app.localImport.active, app.libraryMove, nav.libraryTab]),
        builder: (context, _) {
          final desk = isDesktop(context), saved = widget.saved;
          final tabs = libraryTabs(), c = saved ? app.shelf.saved : shownCategory();
          final rows = _rows = _rowsFor(c);
          final beside = roomy && app.settings.b('lib.panel') && _allRows(c).isNotEmpty;
          final asList = desk && (c.display.isEmpty ? app.settings.s('grid.layout') : c.display) == 'list';
          selection.order = [for (final r in rows) r.title.gallery.key];
          final total = saved ? savedTitles(app.shelf, app.library).length : libraryCount(app.shelf);
          final filters = c.filter.length;
          final inSidebar = desk && app.settings.b('side.categories') && app.settings.s('side.mode') != 'icons' && MediaQuery.sizeOf(context).width >= 900;
          final showTabs = !saved && !inSidebar, inBar = saved && DownloadsHeading.fits(context, width);
          final moved = saved ? 0 : app.shelf.movedDownloads;
          final banner = moved == 0 ? null : _MovedBanner(moved);
          final away = app.library.away == null ? null : const _AwayBanner();
          final importing = app.localImport.active.value ? const ImportBanner() : null;
          final moving = saved ? null : switch (app.libraryMove.value) { final m? => MoveBanner(m), null => null };

          final count = total == 0 || !app.settings.b('lib.count')
              ? null
              : rows.length == total && (c.id == Shelf.allId || saved)
                  ? plural(total, '1 title', '{n} titles')
                  : tr('{n} of {total}', {'n': rows.length, 'total': total});
          final heading = !showTabs
              ? null
              : CategoryLine(
                  tabs: tabs,
                  current: c,
                  swipe: _swipe,
                  label: tabLabel,
                  onPick: (t) => _categories.currentState?.slideTo(tabs.indexOf(t)),
                  onMenu: (b, t, at) => showActions(b, at: at, categoryActions(context, t)),
                  onAdd: () => newCategory(context));
          final header = desk
              ? null
              : PaneHeader(
                  key: _header,
                  child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    ?away,
                    ?importing,
                    ?moving,
                    ?banner,
                    if (saved) const Padding(padding: EdgeInsets.only(bottom: 8), child: DownloadsSwitch()),
                    if (count != null && heading != null) Text(count, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Palette(context).muted)),
                  ]));
          final swipes = showTabs && header != null && app.settings.b('lib.swipe');
          final deskBar = [
            ?away,
            ?importing,
            ?moving,
            ?banner,
            if (saved && !inBar) const DownloadsSwitch(),
            if (count != null && heading != null) Text(count, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Palette(context).muted)),
          ];
          Widget withHeader(Widget w) => header == null ? w : Column(children: [header, Expanded(child: w)]);
          final empty = total == 0
              ? saved
                  ? tr('Nothing saved in {folder}', {'folder': app.folder.named(app.root)})
                  : tr('Nothing here yet')
              : query.isNotEmpty || filters > 0
                  ? tr('No matches')
                  : tr('Nothing in {category} yet', {'category': c.name});
          final docks = desk && width > 440, docked = docks && _options;
          final own = beside || docked ? width - Beside.panelOf(width) : width;
          final filtersLabel = tr('Filters: {n}', {'n': filters});
          final others = 3 * 48 + (filters == 0 || inBar ? 0.0 : 16 + measureText(context, filtersLabel, Theme.of(context).textTheme.labelLarge).width);
          void openOptions() => docks ? _showOptions(!_options) : showLibraryOptions(context, c);
          // Beside the switch there's no room for its name.
          final options = inBar && filters > 0
              ? IconButton(tooltip: filtersLabel, icon: Badge(label: Text('$filters'), child: const Icon(Icons.filter_list, size: 20)), onPressed: openOptions)
              : BarAction(Icons.filter_list, filters == 0 ? tr('Filter, sort and display') : filtersLabel, openOptions, iconOnly: filters == 0);
          final label = saved ? tr('Search downloads') : tr('Search the library');
          final search = BarAction(Icons.search, label, _openSearch, iconOnly: true);
          final books = _reading(c);
          Widget grid(Size room) {
            final columns = asList ? LibraryColumns(room.width - 48) : null;
            final head = columns?.head(context, sort: c.sort, onSort: (s) => _sort(c, s));
            Widget list(List<Widget> top, Widget? end, ScrollPhysics? physics) => GalleryGrid(
                rows.length,
                (i) => _card(rows[i], saved, beside: beside, columns: columns),
                controller: _scroll,
                header: header,
                top: top,
                end: end,
                physics: physics,
                rowHeight: columns == null ? null : ListColumns.height(context));
            final covers = LibraryTop(category: c.id, books: beside ? const [] : books, room: room, scroll: _scroll, behind: _behind, hidden: searching, grid: list);
            return head == null ? covers : Column(children: [head, Expanded(child: covers)]);
          }
          final page = Pane(
            clear: beside,
            behind: saved ? null : CoverBehind(_behind, scroll: _scroll),
            fadeFrom: () => _behind.until,
            title: saved ? tr('Downloads') : desk && c.id != Shelf.allId ? c.name : tr('Library'),
            heading: inBar ? const DownloadsHeading() : heading,
            subtitle: heading == null ? count : null,
            search: roomy || !searching && query.isEmpty
                ? null
                : BarSearch(desk ? tr('Search: text, artist:name, -tag, pages:>20') : tr('Search: text, artist:x, -tag'),
                    controller: _text,
                    focus: _search,
                    from: _icon,
                    onChanged: (v) => setState(() => query = v),
                    onClosed: () => setState(() => searching = false)),
            actions: [
              if (roomy) ..._tools(context, c, label, inBar ? math.min(own * .6, own - DownloadsHeading.widthOf(context) - 52) : own * .6, others) else KeyedSubtree(key: _icon, child: search),
              if (desk)
                BarAction(asList ? Icons.grid_view : Icons.view_list, asList ? tr('Show as covers') : tr('Show as a list'), () => _switchView(c, asList), iconOnly: true),
              options,
              MenuButton(moreIcon(context), tr('More'), () => [
                    if (!saved) MenuAct(c.id == Shelf.allId ? tr('Check the library for new chapters') : tr('Check {category} for new chapters', {'category': c.name}), () => _checkNow(c), icon: Icons.new_releases_outlined),
                    MenuAct(tr('Open a random title'), rows.isEmpty ? null : () {
                      final r = (rows.toList()..shuffle()).first.title;
                      openDetail(context, r.gallery, item: r.item);
                    }, icon: Icons.casino_outlined),
                    const MenuAct.divider(),
                    ...importActions(context),
                    MenuAct(tr('Rescan folder'), app.rescan, icon: Icons.refresh),
                    if (!saved) ...[
                      if (total > 0) MenuAct(tr('Migrate library'), () => openMigrate(context), icon: Icons.published_with_changes),
                      const MenuAct.divider(),
                      MenuAct(tr('Edit categories'), () => openCategories(context), icon: Icons.label_outline),
                    ],
                  ]),
            ],
            toolbar: desk
                ? deskBar.isEmpty
                    ? null
                    : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        for (final (i, w) in deskBar.indexed) Padding(padding: EdgeInsets.only(top: i == 0 ? 0 : 10), child: w),
                      ])
                : null,
            header: header == null ? null : _header,
            body: LayoutBuilder(builder: (context, box) {
              final room = _roomOf(context, box.biggest);
              return _SwipeCategories(
              key: _categories,
              enabled: swipes,
              swipe: _swipe,
              selection: selection,
              index: tabs.indexOf(c),
              count: tabs.length,
              go: (i) {
                nav.libraryTab.value = tabs[i].id;
                // It comes in from the top, as shown beside the old one.
                if (_scroll.hasClients) _scroll.jumpTo(0);
              },
              peek: (i) => _peek(tabs[i], room),
              warm: (i) => _rowsFor(tabs[i]),
              child: GridLayout(
              layout: c.display,
              child: rows.isEmpty
                  ? Watch(
                      on: [app.library.scanningPart, app.bringingIn],
                      builder: (_, _) => app.bringingIn.value
                          ? withHeader(EmptyState(Icons.sync, tr('Updating your library…')))
                          : app.library.scanning
                          ? withHeader(const Center(child: Spinner()))
                          : withHeader(total == 0 && filters == 0
                              ? EmptyLibrary(empty, browse: !saved)
                              : EmptyState(Icons.collections_bookmark_outlined, empty,
                                  page: true, action: filters > 0 ? OutlinedButton(onPressed: () => setAll(c), child: Text(tr('Clear filters'))) : null)))
                      : SelectionScope(
                          selection: selection,
                          actions: (b) {
                            final picked = _picked();
                            final outside = [for (final g in picked) if (!app.shelf.contains(g)) g];
                            return [
                              if (saved && outside.isNotEmpty)
                                BarAction(Icons.bookmark_add_outlined, tr('Add to library'), () async {
                                  await addToLibrary(b, outside);
                                  selection.clear();
                                })
                              else
                                BarAction(Icons.label_outline, tr('Categories'), () => changeCategories(b, picked)),
                              if (picked.any(app.shelf.contains))
                                BarAction(Icons.bookmark_remove_outlined, tr('Remove'), () async {
                                  await removeFromLibrary(b, [for (final g in picked) if (app.shelf.contains(g)) g]);
                                  selection.clear();
                                }),
                              if (picked.any((g) => app.shelf.contains(g) && g.source != 'local'))
                                BarAction(Icons.published_with_changes, tr('Migrate'), () {
                                  final titles = [for (final g in picked) if (app.shelf[g.seriesKey] case final e?) e.gallery];
                                  selection.clear();
                                  openLibraryMove(b, titles: titles);
                                }),
                              if (picked.any((g) => !(savedFor(g)?.linked ?? true))) BarAction(Icons.delete_outline, tr('Delete'), _deletePicked),
                            ];
                          },
                          // Pull to check for new chapters, like other readers.
                          child: saved || desk ? grid(room) : RefreshIndicator(onRefresh: () async => unawaited(_checkNow(c)), child: grid(room)),
                        ),
            ),
            );
            }),
          );
          if (!desk) return page;
          return Beside(
              on: beside || docked,
              follow: _pick,
              shown: (_) => beside ? pickedInLibrary(_pick, _allRows(c), books) : null,
              instead: docked ? _OptionsPanel(c, onClose: () => _showOptions(false)) : null,
              child: page);
        },
      );
}

void setAll(ShelfCategory c) {
  c.filter.clear();
  app.shelf.categoryChanged(c);
}

/// Filter, sort and display in one sheet, like Mihon. Changes apply right away.
Future<void> showLibraryOptions(BuildContext context, ShelfCategory c) {
  _workOutAhead(c);
  final w = _LibraryOptions(c);
  return showPanel<void>(context, heightFactor: .7, handle: true, window: const Size(520, 560), builder: (_) => w);
}

void _workOutAhead(ShelfCategory c) {
  // Most unread and the Unread filter need every title's count, and Title and Source its title in
  // lower case: worked out a little at a time while the options open, not all in the frame that sorts
  // (nor in the one that shows them).
  WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(inSlices(app.libraryRows.titlesFor(c), (t) {
        app.libraryRows.unreadOf(t);
        foldedTitle(t.gallery);
      })));
}

/// Material's tabs, or Apple's segmented control in the iOS style, over the same pages.
class _OptionTabs extends StatelessWidget {
  final List<String> labels;
  const _OptionTabs(this.labels);

  @override
  Widget build(BuildContext context) {
    if (!iosStyle(context)) return TabBar(tabs: [for (final l in labels) Tab(text: l)]);
    final tabs = DefaultTabController.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: ListenableBuilder(
        listenable: tabs,
        builder: (_, _) => AppSegments(
          segments: [for (final (i, l) in labels.indexed) (i, l)],
          selected: tabs.index,
          onChanged: (i) => tabs.animateTo(i, duration: Motion.on ? Motion.medium : Duration.zero),
        ),
      ),
    );
  }
}

/// What a category's list can be filtered, sorted and shown by.
class _Options {
  const _Options(this.c);
  final ShelfCategory c;

  static Listenable get changes => Listenable.merge([app.shelf, app.shelf.categorySettings, app.settings]);

  bool get _saved => c.id == Shelf.savedId;

  void _set(String k, Object? v) {
    v == null ? c.filter.remove(k) : c.filter[k] = v;
    app.shelf.categoryChanged(c);
  }

  static Widget _pick(BuildContext context, String title, bool on, VoidCallback tap, {IconData? icon}) => FieldRow(
      title: title,
      leading: icon == null ? null : Icon(icon, size: 20),
      small: true,
      onTap: tap,
      selected: on,
      control: SizedBox(width: 40, child: on ? Icon(Icons.check, color: Palette(context).s.primary) : null));

  static Widget _switch(String title, bool on, ValueChanged<bool> set) =>
      FieldRow(title: title, small: true, onTap: () => set(!on), control: AppSwitch(value: on, onChanged: set));

  List<Widget> have(BuildContext context) {
    final f = c.filter;
    final (key, yes, no) = _saved ? ('library', tr('In the library'), tr('Not in the library')) : ('downloaded', tr('Downloaded'), tr('Not downloaded'));
    return [
      _switch(tr('Unread'), f['unread'] == true, (v) => _set('unread', v ? true : null)),
      for (final (title, v) in [(yes, 'yes'), (no, 'no')]) _pick(context, title, f[key] == v, () => _set(key, f[key] == v ? null : v)),
    ];
  }

  /// Each filter that picks one of several: its name, its key and what there is.
  List<(String, String, Map<String, String>)> get lists {
    final all = app.libraryRows.titlesFor(c);
    final sources = {for (final t in all) t.gallery.source}.toList()..sort();
    return [
      (tr('Source'), 'source', {for (final s in sources) s: s == 'local' ? tr('Local') : sourceNameOf(s)}),
      (tr('Language'), 'language', {for (final l in app.libraryRows.languagesIn(c, all)) l: l}),
    ].where((l) => l.$3.length > 1).toList();
  }

  List<Widget> rowsOf(BuildContext context, (String, String, Map<String, String>) list) {
    final (_, key, choices) = list;
    return [for (final e in choices.entries) _pick(context, e.value, c.filter[key] == e.key, () => _set(key, c.filter[key] == e.key ? null : e.key))];
  }

  /// [list] as one row that opens its choices.
  Widget menuOf((String, String, Map<String, String>) list) {
    final (title, key, choices) = list;
    final now = c.filter[key];
    return Builder(
      builder: (context) => FieldRow(
        title: title,
        small: true,
        control: Row(mainAxisSize: MainAxisSize.min, children: [
          Flexible(
              child: Text(choices[now] ?? tr('Any'),
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: now == null ? Palette(context).muted : Palette(context).s.primary))),
          choiceArrow(context),
        ]),
        onTap: () => showActions(context, [
          MenuAct.header(title),
          MenuAct(tr('Any'), () => _set(key, null), checked: now == null),
          for (final e in choices.entries) MenuAct(e.value, () => _set(key, e.key), checked: now == e.key),
        ]),
      ),
    );
  }

  List<Widget> sorts(BuildContext context) => [
        for (final e in librarySorts.entries)
          _pick(context, e.value, c.sort == e.key, () {
            c.sort = e.key;
            app.shelf.categoryChanged(c);
          }),
      ];

  List<Widget> covers(BuildContext context) {
    void show(String layout) {
      c.display = layout;
      app.shelf.categoryChanged(c);
    }

    return [
      _pick(context, tr('Same as everywhere ({layout})', {'layout': gridLayouts[app.settings.s('grid.layout')]?.$1.toLowerCase()}), c.display.isEmpty,
          () => show(''), icon: Icons.settings_outlined),
      for (final e in gridLayouts.entries) _pick(context, e.value.$1, c.display == e.key, () => show(e.key), icon: e.value.$2),
      if (coversPerRow(context))
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 8, children: [Text(tr('Covers per row'), style: RowText.title(context)), const CoversPerRow()]),
        )
      else
        FieldRow(
          title: tr('Cover size'),
          wide: true,
          control: AppSlider(value: coverWidth(context).clamp(90, 420), min: 90, max: 420, onChanged: (v) => app.settings.set('grid.width', v)),
        ),
    ];
  }

  List<Widget> get tabs => _saved
      ? const []
      : [
          Section(title: tr('Tabs'), children: [
            _switch(tr('Show how many titles each tab holds'), app.settings.b('lib.tabCounts'), (v) => app.settings.set('lib.tabCounts', v)),
          ]),
        ];
}

/// The options beside the list on computers, which shows each change as it's made.
class _OptionsPanel extends StatefulWidget {
  const _OptionsPanel(this.c, {required this.onClose});
  final ShelfCategory c;
  final VoidCallback onClose;
  @override
  State<_OptionsPanel> createState() => _OptionsPanelState();
}

class _OptionsPanelState extends State<_OptionsPanel> {
  @override
  void initState() {
    super.initState();
    _workOutAhead(widget.c);
  }

  @override
  void didUpdateWidget(_OptionsPanel old) {
    super.didUpdateWidget(old);
    if (old.c.id != widget.c.id) _workOutAhead(widget.c);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: _Options.changes,
        builder: (context, _) {
          final c = widget.c, o = _Options(c);
          return SidePanel(
            title: c.name,
            line: false,
            onClose: widget.onClose,
            actions: [if (c.filter.isNotEmpty) TextButton(onPressed: () => setAll(c), child: Text(tr('Clear filters')))],
            child: ListView(primary: false, padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
              Section(title: tr('Filter'), children: [...o.have(context), for (final l in o.lists) o.menuOf(l)]),
              Section(title: tr('Sort'), children: o.sorts(context)),
              Section(title: tr('Display'), children: o.covers(context)),
              ...o.tabs,
            ]),
          );
        },
      );
}

class _LibraryOptions extends StatelessWidget {
  final ShelfCategory c;
  const _LibraryOptions(this.c);

  @override
  Widget build(BuildContext context) => DefaultTabController(
        length: 3,
        child: ListenableBuilder(
          listenable: _Options.changes,
          builder: (context, _) {
            Widget page(List<Widget> children) => ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 24), children: children);
            final f = c.filter, o = _Options(c);
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 8, 0),
                child: Row(children: [
                  Expanded(child: Text(c.name, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700))),
                  if (f.isNotEmpty) TextButton(onPressed: () => setAll(c), child: Text(tr('Clear filters'))),
                  sheetClose(context),
                ]),
              ),
              _OptionTabs([f.isEmpty ? tr('Filter') : tr('Filter ({n})', {'n': f.length}), tr('Sort'), tr('Display')]),
              Expanded(
                child: TabBarView(children: [
                  page([
                    Section(children: o.have(context)),
                    for (final l in o.lists) Section(title: l.$1, children: o.rowsOf(context, l)),
                  ]),
                  page([Section(children: o.sorts(context))]),
                  page([Section(title: tr('Covers'), children: o.covers(context)), ...o.tabs]),
                ]),
              ),
            ]);
          },
        ),
      );
}

/// Swiping sideways moves between categories: the list follows the finger, and past a quarter
/// of the width (or on a fling) the next one slides in.
class _SwipeCategories extends StatefulWidget {
  final bool enabled;
  final CategorySwipe swipe;
  final Selection selection;

  /// The shown category's place among [count].
  final int index, count;
  final void Function(int index) go;

  /// Category [index]'s list as it shows beside the shown one, and its rows worked out ahead.
  final Widget Function(int index) peek;
  final void Function(int index) warm;
  final Widget child;
  const _SwipeCategories(
      {super.key,
      required this.enabled,
      required this.swipe,
      required this.selection,
      required this.index,
      required this.count,
      required this.go,
      required this.peek,
      required this.warm,
      required this.child});

  @override
  State<_SwipeCategories> createState() => _SwipeCategoriesState();
}

class _SwipeCategoriesState extends State<_SwipeCategories> with SingleTickerProviderStateMixin {
  late final _settle = AnimationController(vsync: this)
    ..addListener(_settling)
    ..addStatusListener(_settled);
  double _from = 0;

  /// Where the slide ends: 0 back in place, or ±1, the category beside, which then takes over.
  int _to = 0;

  /// The shown category: moves on as soon as a swipe takes over, before the page is built for it.
  late int _at = widget.index;
  double get _width => widget.swipe.width;
  bool _canGo(int step) => _at + step >= 0 && _at + step < widget.count;

  /// Built once per swipe.
  final _peeks = <int, Widget>{};

  /// How far the neighbours are prepared, once the list has been still a moment, one step per
  /// moment (each can take a frame): 1 their rows, 2 the next one's list, 3 the one before's,
  /// kept built offstage so a swipe doesn't build one in its first frame.
  int _ready = 0;
  Timer? _prepare;

  void _prepareSoon() {
    _prepare?.cancel();
    _prepare = Timer(Duration(milliseconds: const [400, 100, 500][_ready.clamp(0, 2)]), () {
      if (!mounted || !widget.enabled || _ready >= 3) return;
      if (_ready == 0) {
        for (final step in const [1, -1]) {
          if (_canGo(step)) widget.warm(_at + step);
        }
        _ready = 1;
      } else {
        setState(() => _ready++);
      }
      _prepareSoon();
    });
  }

  void _forget() {
    _peeks.clear();
    _ready = 0;
    _prepareSoon();
  }

  @override
  void initState() {
    super.initState();
    _prepareSoon();
  }

  @override
  void dispose() {
    _prepare?.cancel();
    _settle.dispose();
    super.dispose();
  }

  void _settling() => widget.swipe.value = _from + (_to - _from) * Curves.easeOutCubic.transform(_settle.value);

  // The next category slides all the way in before it takes over, so the frame that builds its
  // list (the longest of a swipe) has nothing moving on screen.
  void _settled(AnimationStatus s) {
    if (s == AnimationStatus.completed) _takeOver(done: true);
  }

  /// The category slid towards becomes the shown one, where it is now: at the end of its slide,
  /// or when a new swipe catches it on the way, which then goes on from it.
  void _takeOver({bool done = false}) {
    final step = _to;
    if (step == 0) return;
    final o = done ? 0.0 : widget.swipe.value - step;
    _to = 0;
    _at = widget.swipe.far ?? _at + step;
    widget.swipe.far = null;
    _forget(); // its neighbours are different now
    widget.go(_at);
    widget.swipe.value = o;
  }

  /// Its name was tapped: it slides in from its side, however far it is.
  void slideTo(int index) {
    _settle.stop();
    _takeOver();
    if (index == _at) return;
    if (!widget.enabled || !Motion.on || widget.selection.active) return widget.go(index);
    final step = index > _at ? 1 : -1;
    if (index != _at + step) _peeks.remove(step);
    widget.swipe.far = index;
    _slide(step, widget.swipe.value);
  }

  void _slide(int to, double from) {
    _from = from;
    _to = to;
    _settle
      ..duration = Motion.of(Motion.medium)
      ..forward(from: 0);
  }

  void _start(DragStartDetails _) {
    _settle.stop();
    _takeOver();
  }

  @override
  void didUpdateWidget(_SwipeCategories old) {
    super.didUpdateWidget(old);
    _at = widget.index;
    // Titles changed: the neighbours are built again once it's still (each is a whole grid, and
    // rebuilding both with every key typed in search cost each keystroke a dropped frame).
    if (widget.swipe.value == 0) _forget();
  }

  void _update(DragUpdateDetails d) {
    var o = widget.swipe.value - d.delta.dx / _width;
    // Past the first or last category it only gives a little.
    if (!_canGo(o.sign.toInt())) o = (widget.swipe.value - d.delta.dx / _width / 4).clamp(-0.08, 0.08);
    widget.swipe.value = o.clamp(-1.0, 1.0);
  }

  void _end(DragEndDetails d) {
    final o = widget.swipe.value, v = -(d.primaryVelocity ?? 0) / _width;
    final step = o > 0.25 || (v > 1 && o > 0) ? 1 : o < -0.25 || (v < -1 && o < 0) ? -1 : 0;
    _slide(step != 0 && _canGo(step) ? step : 0, o);
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    // Sized by its parent, so the slide (rebuilt inside the LayoutBuilder every frame) lays out
    // only itself, not the whole page.
    return SizedBox.expand(child: LayoutBuilder(builder: (context, box) {
      widget.swipe.width = box.maxWidth;
      return ListenableBuilder(
        listenable: widget.selection,
        builder: (context, child) => GestureDetector(
          // The category sliding in takes no touches of its own, and a swipe may start on it.
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart: widget.selection.active ? null : _start,
          onHorizontalDragUpdate: widget.selection.active ? null : _update,
          onHorizontalDragEnd: widget.selection.active ? null : _end,
          child: child,
        ),
        child: ClipRect(
          child: ValueListenableBuilder<double>(
            valueListenable: widget.swipe,
            builder: (_, o, child) {
              final shown = o > 0 ? 1 : o < 0 ? -1 : 0;
              Widget? side(int step) {
                final on = step == shown, kept = _ready >= (step == 1 ? 2 : 3);
                if (!_canGo(step) || !on && !kept) return null;
                return Positioned.fill(
                  key: ValueKey(step),
                  // Its list isn't the page's: the bars and title follow only the real one.
                  child: NotificationListener<Notification>(
                    onNotification: (_) => true,
                    child: Offstage(
                    offstage: !on,
                    child: TickerMode(
                      enabled: on,
                      child: Transform.translate(offset: Offset((step - o) * _width, 0), child: _peeks[step] ??= widget.peek(widget.swipe.far ?? _at + step)),
                    ),
                  ),
                  ),
                );
              }

              return Stack(children: [
                Transform.translate(offset: Offset(-o * _width, 0), child: child),
                ?side(-1),
                ?side(1),
              ]);
            },
            child: widget.child,
          ),
        ),
      );
    }));
  }
}

/// Shown once after downloads stopped being part of the library: where they went, and a way back.
/// The library's folder can't be reached; its titles stay.
class _AwayBanner extends StatelessWidget {
  const _AwayBanner();

  Future<void> _look(BuildContext context) async {
    if (!await app.library.look() && context.mounted) toast(context, '${app.library.whyAway()}');
  }

  Future<void> _empty(BuildContext context) async {
    try {
      await app.library.startEmpty();
    } on FileSystemException catch (e) {
      if (context.mounted) toast(context, tr("Hon can't write to {folder}: {error}", {'folder': app.folder.named(app.root), 'error': whyFile(e)}));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), why = app.library.away;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: p.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.md), side: p.side),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 6),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Icon(Icons.link_off, size: 20, color: p.muted),
              const SizedBox(width: 12),
              Expanded(child: Text('${app.library.whyAway()}', style: Theme.of(context).textTheme.bodyMedium)),
              const SizedBox(width: 8),
            ]),
            Wrap(alignment: WrapAlignment.end, children: [
              if (why?.maybeMeant ?? false) TextButton(onPressed: () => _empty(context), child: Text(tr('Use it empty'))),
              if (why == Away.closed)
                TextButton(onPressed: () => askLibraryFolder(context, lost: true), child: Text(tr('Library folder…')))
              else
                TextButton(onPressed: () => _look(context), child: Text(tr('Look again'))),
            ]),
          ]),
        ),
      ),
    );
  }
}

class _MovedBanner extends StatelessWidget {
  final int count;
  const _MovedBanner(this.count);

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: p.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.md), side: p.side),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 6),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(plural(count, 'Your download is now in Downloads › Saved. The library holds what you add to it.', 'Your {n} downloads are now in Downloads › Saved. The library holds what you add to it.'), style: text.bodyMedium),
            Wrap(alignment: WrapAlignment.end, children: [
              TextButton(onPressed: () => app.shelf.movedDownloads = 0, child: Text(tr('OK'))),
              TextButton(
                onPressed: () {
                  app.shelf.addAll([for (final i in notInLibrary(app.shelf, app.library)) i.gallery]);
                  app.shelf.movedDownloads = 0;
                },
                child: Text(count == 1 ? tr('Add it to the library') : tr('Add them to the library')),
              ),
            ]),
          ]),
        ),
      ),
    );
  }
}
