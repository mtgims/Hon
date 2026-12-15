import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/blacklist.dart';
import '../core/chapter_filter.dart';
import '../core/models.dart';
import '../core/query.dart';
import '../core/shelf.dart';
import '../core/store.dart' show inSlices;
import '../core/l10n.dart';
import '../core/telemetry.dart';
import 'best_versions.dart' show BetterSourcesScreen;
import 'desktop.dart';
import 'gallery_card.dart';
import 'settings_screen.dart';
import 'shelf_ui.dart';
import 'shell.dart';
import 'tokens.dart';
import 'widgets.dart';

/// Shared with the sidebar.
final libraryTab = ValueNotifier<String>(Shelf.allId);

/// Unless the user wants All every time.
void restoreLibraryTab() {
  libraryTab.removeListener(_keepTab);
  libraryTab.value = app.settings.s('lib.openOn') == 'last' ? app.settings.libraryTab ?? Shelf.allId : Shelf.allId;
  libraryTab.addListener(_keepTab);
}

void _keepTab() => app.settings.libraryTab = libraryTab.value == Shelf.allId ? null : libraryTab.value;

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
  return tabs.firstWhere((c) => c.id == libraryTab.value, orElse: () => tabs.first);
}

Map<String, String> get librarySorts => {'added': tr('Recently added'), 'read': tr('Last read'), 'title': tr('Title'), 'artist': tr('Artist'), 'source': tr('Source'), 'unread': tr('Most unread')};

/// Downloads › Saved lists the disk, everything else the library.
List<LibraryTitle> titlesFor(ShelfCategory c) =>
    c.id == Shelf.savedId ? savedTitles(app.shelf, app.library) : libraryTitles(app.shelf, app.library);

/// The unread count is worked out when a card shows it, unless the category filters or sorts by
/// it.
extension type const LibraryRow(LibraryTitle title) {
  int? get unread => _unreadOf(title);
}

Set<String> _languages(Gallery g) => {
      for (final l in g.language.split(', ')) if (l.isNotEmpty) l.toLowerCase(),
      for (final c in g.chapters) if (c.language.isNotEmpty) c.language.toLowerCase(),
    };

// The options sheet is built again on every pick, and listing languages goes through every chapter
// of every title: kept until the titles or the downloads change.
(Object, List<String>)? _languageList;

/// How often the options sheet's languages were listed.
@visibleForTesting
int languagesWorkedOut = 0;

List<String> _languagesIn(ShelfCategory c, List<LibraryTitle> titles) {
  final key = (app.shelf, app.shelf.generation, app.library, app.library.generation, c.id == Shelf.savedId);
  if (_languageList case (final at, final list) when at == key) return list;
  languagesWorkedOut++;
  final list = {for (final t in titles) ..._languages(t.gallery)}.toList()..sort();
  _languageList = (key, list);
  return list;
}

// Counting a long series' unread chapters walks all of them, for every title of every category.
final _unread = Expando<(Object, int?)>();

/// How often a category's rows and a title's unread chapters were worked out.
@visibleForTesting
int rowsWorkedOut = 0, unreadCounted = 0;

/// Kept until that series' reading, the downloads or the settings change.
int? _unreadOf(LibraryTitle t) {
  final g = t.gallery, stamp = (app.history.versionOf(g.seriesKey), app.settings.chapterGeneration, t.item);
  if (_unread[g] case (final at, final n) when at == stamp) return n;
  unreadCounted++;
  final n = unreadIn(t, finished: app.history.finishedIn(g.seriesKey), filter: app.settings.chapterFilterFor(t.key));
  _unread[g] = (stamp, n);
  return n;
}

/// What [c]'s rows depend on: they're worked out again when it changes. Reading counts only
/// for a category that sorts or filters by it.
Object rowsKey(ShelfCategory c) {
  final byReading = c.sort == 'read' || c.sort == 'unread' || c.filter['unread'] == true;
  return (c, c.version, app.shelf.generation, app.library.generation, byReading ? app.history.generation : null, app.settings.generation);
}

/// [c]'s rows for the text filter [query], in its order.
List<LibraryRow> libraryRows(ShelfCategory c, String query) {
  rowsWorkedOut++;
  final s = app.settings, f = c.filter;
  final rows = <LibraryRow>[];
  final saved = c.id == Shelf.savedId;
  for (final t in titlesFor(c)) {
    if (c.id != Shelf.allId && !saved && !t.categories.contains(c.id)) continue;
    final g = t.gallery;
    if (!matchesLocal(g, query) || s.verdict(g, 'library').action == BlAction.hide) continue;
    if (!saved && (f['downloaded'] == 'yes' && !t.downloaded || f['downloaded'] == 'no' && t.downloaded)) continue;
    if (saved && (f['library'] == 'yes' && t.entry == null || f['library'] == 'no' && t.entry != null)) continue;
    if (f['source'] case final String src when g.source != src) continue;
    if (f['language'] case final String l when !_languages(g).contains(l)) continue;
    if (f['unread'] == true && _unreadOf(t) == 0) continue;
    rows.add(LibraryRow(t));
  }
  return Telemetry.time('rows.sort', () => _sorted(c, rows), () => {'sort': c.sort, 'n': rows.length});
}

List<LibraryRow> _sorted(ShelfCategory c, List<LibraryRow> rows) {
  final never = DateTime(0);
  Comparable<Object> key(LibraryRow r) {
    final g = r.title.gallery;
    return switch (c.sort) {
      'title' => lowTitle(g),
      'artist' => g.tagsIn('artist').join().toLowerCase(),
      // By source, then by title.
      'source' => '${(app.sources[g.source]?.name ?? g.source).toLowerCase()}\u0000${lowTitle(g)}',
      'read' => app.history.lastReadIn(r.title.key) ?? never,
      'unread' => r.unread ?? 0,
      _ => r.title.added,
    };
  }

  // Each row's key worked out once, not in every comparison; ties keep the rows' order.
  final keys = [for (final r in rows) key(r)];
  final az = const {'title', 'artist', 'source'}.contains(c.sort);
  final order = List.generate(rows.length, (i) => i)
    ..sort((a, b) => switch (az ? keys[a].compareTo(keys[b]) : keys[b].compareTo(keys[a])) { 0 => a - b, final x => x });
  return [for (final i in order) rows[i]];
}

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
      app.shelf.changed(c);
    }, icon: Icons.new_releases_outlined, checked: c.check),
    MenuAct(tr('Download new chapters'), () {
      c.autoDownload = !c.autoDownload;
      app.shelf.changed(c);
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
  /// Downloads › Saved; [switcher] goes where the category tabs would.
  final bool saved;
  final Widget? switcher;
  const LibraryScreen({super.key, this.saved = false, this.switcher});
  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  String query = '';
  bool searching = false;
  final selection = Selection();
  final _header = GlobalKey(), _icon = GlobalKey(), _search = FocusNode(), _text = TextEditingController();

  /// Sideways swipe progress in list widths; the tabs follow it.
  final _swipe = _Swipe();
  final _scroll = ScrollController();

  // Each category's, kept until anything they come from changes, so a build per scroll frame
  // or a swipe doesn't merge and sort the whole library again.
  final _cached = <String, (Object, List<LibraryRow>)>{};
  final _found = <String, (List<LibraryRow>, String, List<LibraryRow>)>{};
  List<LibraryRow> _rows = const [];

  @override
  void dispose() {
    selection.dispose();
    _swipe.dispose();
    _scroll.dispose();
    _search.dispose();
    _text.dispose();
    super.dispose();
  }

  // The same card widget while nothing it shows changed, so Flutter skips it when typing in search.
  // Kept by gallery: the rows' titles are made again whenever the rows are.
  final _cards = Expando<(Object, GalleryCard)>();
  GalleryCard _card(LibraryRow r, bool saved) {
    final t = r.title, stamp = (app.settings.generation, app.library.generation, r.unread, saved, t.item, t.key);
    if (_cards[t.gallery] case (final at, final card) when at == stamp) return card;
    final card = GalleryCard(t.gallery,
        key: ValueKey(t.key), where: 'library', markKept: saved, item: t.item, unread: r.unread, selection: selection);
    _cards[t.gallery] = (stamp, card);
    return card;
  }

  List<LibraryRow> _rowsFor(ShelfCategory c) {
    final key = rowsKey(c);
    final List<LibraryRow> all;
    if (_cached[c.id] case (final at, final rows) when at == key) {
      all = rows;
    } else {
      all = Telemetry.time('rows', () => libraryRows(c, ''), () => {'unread': unreadCounted});
      _cached[c.id] = (key, all);
    }
    if (query.isEmpty) return all;
    // Typing only narrows the sorted rows down.
    if (_found[c.id] case (final at, final q, final rows) when identical(at, all) && q == query) return rows;
    final rows = [for (final r in all) if (matchesLocal(r.title.gallery, query)) r];
    _found[c.id] = (all, query, rows);
    return rows;
  }

  List<Gallery> _picked() => [for (final r in _rows) if (selection.keys.contains(r.title.gallery.key)) r.title.gallery];

  Future<void> _deletePicked() async {
    final l = [for (final r in _rows) if (selection.keys.contains(r.title.gallery.key)) ?r.title.item];
    if (l.isEmpty) return;
    if (!await confirm(context, tr('Delete {n} from disk?', {'n': l.length}), tr('This cannot be undone.'), ok: tr('Delete'), danger: true)) return;
    for (final i in l) {
      try {
        await app.library.delete(i);
      } catch (e) {
        if (mounted) toast(context, tr('Could not delete {title}: {error}', {'title': i.gallery.title, 'error': e}));
      }
    }
    selection.clear();
  }

  void _openSearch() => setState(() => searching = true);

  /// [c]'s top titles, shown beside the list while swiping. Its header is a spacer; the real
  /// one stays put over it.
  Widget _peek(ShelfCategory c) {
    final rows = _rowsFor(c);
    final room = (_header.currentContext?.findRenderObject() as RenderBox?)?.size.height ?? 0;
    return IgnorePointer(
      child: GridLayout(
        layout: c.display,
        child: rows.isEmpty
            ? Padding(padding: EdgeInsets.only(top: room), child: EmptyState(Icons.collections_bookmark_outlined, tr('Nothing in {category} yet', {'category': c.name})))
            : GalleryGrid(
                rows.length,
                (i) => GalleryCard(rows[i].title.gallery, key: ValueKey(rows[i].title.key), where: 'library', item: rows[i].title.item, unread: rows[i].unread),
                header: SizedBox(height: room)),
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
          0 => tr('No new chapters'),
          _ => plural(n, '1 new chapter', '{n} new chapters'),
        },
        action: (n ?? 0) > 0 ? (tr('Show'), () => nav.go('updates')) : null);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.library, app.shelf, app.shelf.categorySettings, app.settings, app.history, libraryTab]),
        builder: (context, _) {
          final desk = isDesktop(context), saved = widget.saved;
          final tabs = libraryTabs(), c = saved ? app.shelf.saved : shownCategory();
          final rows = _rows = _rowsFor(c);
          selection.order = [for (final r in rows) r.title.gallery.key];
          final total = saved ? savedTitles(app.shelf, app.library).length : libraryCount(app.shelf);
          final filters = c.filter.length;
          final inSidebar = desk && app.settings.b('side.categories') && app.settings.s('side.mode') != 'icons' && MediaQuery.sizeOf(context).width >= 900;
          final showTabs = !saved && !inSidebar;
          final moved = saved ? 0 : app.shelf.movedDownloads;
          final banner = moved == 0 ? null : _MovedBanner(moved);

          final header = desk
              ? null
              : _Unswiped(_swipe, child: PaneHeader(
                  key: _header,
                  child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    ?banner,
                    if (widget.switcher case final w?) Padding(padding: const EdgeInsets.only(bottom: 8), child: w),
                    if (showTabs) _CategoryTabs(tabs, c, _swipe, key: ValueKey(tabs.map((t) => '${t.id}:${t.name}').join('\n'))),
                  ])));
          final swipes = showTabs && header != null && app.settings.b('lib.swipe');
          final chips = !desk || !showTabs
              ? null
              : Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: [
                  for (final t in tabs)
                    Builder(
                      builder: (b) => MergeSemantics(
                          child: GestureDetector(
                        onSecondaryTapUp: (d) => showActions(b, at: d.globalPosition, categoryActions(context, t)),
                        onLongPress: () => showActions(b, categoryActions(context, t)),
                        child: ChoiceChip(label: Text(tabLabel(t)), selected: t == c, onSelected: (_) => libraryTab.value = t.id),
                      )),
                    ),
                  ActionChip(avatar: const Icon(Icons.add, size: 16), label: Text(tr('Category')), onPressed: () => newCategory(context)),
                ]);
          final deskBar = [
            ?banner,
            ?widget.switcher,
            ?chips,
          ];
          Widget withHeader(Widget w) => header == null ? w : Column(children: [header, Expanded(child: w)]);
          final empty = total == 0
              ? saved
                  ? tr('Nothing saved in {folder}', {'folder': app.root})
                  : tr('Nothing here yet')
              : query.isNotEmpty || filters > 0
                  ? tr('No matches')
                  : tr('Nothing in {category} yet', {'category': c.name});
          final options = BarAction(Icons.filter_list, filters == 0 ? tr('Filter, sort and display') : tr('Filters: {n}', {'n': filters}),
              () => showLibraryOptions(context, c), iconOnly: filters == 0);
          final label = saved ? tr('Search downloads') : tr('Search the library');
          final search = BarAction(Icons.search, label, _openSearch, iconOnly: true);
          final grid = GalleryGrid(
                rows.length,
                (i) => _card(rows[i], saved),
                controller: _scroll,
                // The swipe clips; the list's own clip would cut off the tabs held in place.
                clip: swipes ? Clip.none : Clip.hardEdge,
                header: header);
          return Pane(
            title: saved ? tr('Downloads') : desk && c.id != Shelf.allId ? c.name : tr('Library'),
            subtitle: total == 0 || !app.settings.b('lib.count')
                ? null
                : rows.length == total && (c.id == Shelf.allId || saved)
                    ? '$total ${total == 1 ? 'title' : 'titles'}'
                    : '${rows.length} of $total',
            search: !searching
                ? null
                : BarSearch(desk ? tr('Search: text, artist:name, -tag, pages:>20') : tr('Search: text, artist:x, -tag'),
                    controller: _text,
                    focus: _search,
                    from: _icon,
                    onChanged: (v) => setState(() => query = v),
                    onClosed: () => setState(() => searching = false)),
            actions: [
              KeyedSubtree(key: _icon, child: search),
              options,
              MenuButton(moreIcon(context), tr('More'), () => [
                    if (!saved) MenuAct(c.id == Shelf.allId ? tr('Check the library for new chapters') : tr('Check {category} for new chapters', {'category': c.name}), () => _checkNow(c), icon: Icons.new_releases_outlined),
                    MenuAct(tr('Open a random title'), rows.isEmpty ? null : () {
                      final r = (rows.toList()..shuffle()).first.title;
                      openDetail(context, r.gallery, item: r.item);
                    }, icon: Icons.casino_outlined),
                    MenuAct(tr('Rescan folder'), app.library.scan, icon: Icons.refresh),
                    if (!saved) ...[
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
            body: _SwipeCategories(
              enabled: swipes,
              swipe: _swipe,
              selection: selection,
              index: tabs.indexOf(c),
              count: tabs.length,
              go: (i) {
                libraryTab.value = tabs[i].id;
                // It comes in from the top, as shown beside the old one.
                if (_scroll.hasClients) _scroll.jumpTo(0);
              },
              peek: (i) => _peek(tabs[i]),
              warm: (i) => _rowsFor(tabs[i]),
              child: GridLayout(
              layout: c.display,
              child: rows.isEmpty
                  ? ValueListenableBuilder(
                      valueListenable: app.library.scanning,
                      builder: (_, scanning, _) => scanning
                          ? withHeader(const Center(child: Spinner()))
                          : withHeader(EmptyState(Icons.collections_bookmark_outlined, empty,
                              action: filters > 0 ? OutlinedButton(onPressed: () => setAll(c), child: Text(tr('Clear filters'))) : null)))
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
                              if (app.sources.length > 1 && picked.any((g) => app.shelf.contains(g) && app.sources.containsKey(g.source)))
                                BarAction(Icons.compare_arrows, tr('Better sources'), () {
                                  final titles = [for (final g in picked) if (app.shelf.contains(g) && app.sources.containsKey(g.source)) app.shelf[g.seriesKey]!.gallery];
                                  selection.clear();
                                  Navigator.of(b).push(MaterialPageRoute<void>(builder: (_) => BetterSourcesScreen(titles)));
                                }),
                              if (picked.any((g) => savedFor(g) != null)) BarAction(Icons.delete_outline, tr('Delete'), _deletePicked),
                            ];
                          },
                          // Pull to check for new chapters, like other readers.
                          child: saved || desk ? grid : RefreshIndicator(onRefresh: () async => unawaited(_checkNow(c)), child: grid),
                        ),
            ),
            ),
          );
        },
      );
}

void setAll(ShelfCategory c) {
  c.filter.clear();
  app.shelf.changed(c);
}

/// Filter, sort and display in one sheet, like Mihon. Changes apply right away.
Future<void> showLibraryOptions(BuildContext context, ShelfCategory c) {
  // Most unread and the Unread filter need every title's count, and Title and Source its title in
  // lower case: worked out a little at a time while the sheet opens, not all in the frame that sorts
  // (nor in the one that shows the sheet).
  WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(inSlices(titlesFor(c), (t) {
        _unreadOf(t);
        lowTitle(t.gallery);
      })));
  final w = _LibraryOptions(c);
  return isDesktop(context)
      ? showDialog<void>(
          animationStyle: Motion.popup,
          context: context,
          builder: (_) => Dialog(
              clipBehavior: Clip.antiAlias, child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 520, maxHeight: 560), child: w)))
      : showPanel<void>(context, heightFactor: .7, handle: true, builder: (_) => w);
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

class _LibraryOptions extends StatelessWidget {
  final ShelfCategory c;
  const _LibraryOptions(this.c);

  void _set(String k, Object? v) {
    v == null ? c.filter.remove(k) : c.filter[k] = v;
    app.shelf.changed(c);
  }

  @override
  Widget build(BuildContext context) => DefaultTabController(
        length: 3,
        child: ListenableBuilder(
          listenable: Listenable.merge([app.shelf, app.shelf.categorySettings, app.settings]),
          builder: (context, _) {
            final p = Palette(context);
            Widget mark(bool on) => SizedBox(width: 40, child: on ? Icon(Icons.check, color: p.s.primary) : null);
            Widget pick(String title, bool on, VoidCallback tap, {IconData? icon}) =>
                FieldRow(title: title, leading: icon == null ? null : Icon(icon, size: 20), small: true, onTap: tap, selected: on, control: mark(on));
            Widget page(List<Widget> children) => ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 24), children: children);
            final f = c.filter, saved = c.id == Shelf.savedId;
            final all = titlesFor(c);
            final sources = {for (final t in all) t.gallery.source}.toList()..sort();
            final langs = _languagesIn(c, all);
            String sourceName(String s) => app.sources[s]?.name ?? (s == 'local' ? tr('Local') : s);
            final (key, yes, no) = saved ? ('library', tr('In the library'), tr('Not in the library')) : ('downloaded', tr('Downloaded'), tr('Not downloaded'));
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
                    Section(children: [
                      FieldRow(
                          title: tr('Unread'),
                          small: true,
                          onTap: () => _set('unread', f['unread'] == true ? null : true),
                          control: AppSwitch(value: f['unread'] == true, onChanged: (v) => _set('unread', v ? true : null))),
                      pick(yes, f[key] == 'yes', () => _set(key, f[key] == 'yes' ? null : 'yes')),
                      pick(no, f[key] == 'no', () => _set(key, f[key] == 'no' ? null : 'no')),
                    ]),
                    if (sources.length > 1)
                      Section(title: tr('Source'), children: [
                        for (final s in sources) pick(sourceName(s), f['source'] == s, () => _set('source', f['source'] == s ? null : s)),
                      ]),
                    if (langs.length > 1)
                      Section(title: tr('Language'), children: [
                        for (final l in langs) pick(l, f['language'] == l, () => _set('language', f['language'] == l ? null : l)),
                      ]),
                  ]),
                  page([
                    Section(children: [
                      for (final e in librarySorts.entries)
                        pick(e.value, c.sort == e.key, () {
                          c.sort = e.key;
                          app.shelf.changed(c);
                        }),
                    ]),
                  ]),
                  page([
                    Section(title: tr('Covers'), children: [
                      pick(tr('Same as everywhere ({layout})', {'layout': gridLayouts[app.settings.s('grid.layout')]?.$1.toLowerCase()}), c.display.isEmpty, () {
                        c.display = '';
                        app.shelf.changed(c);
                      }, icon: Icons.settings_outlined),
                      for (final e in gridLayouts.entries)
                        pick(e.value.$1, c.display == e.key, () {
                          c.display = e.key;
                          app.shelf.changed(c);
                        }, icon: e.value.$2),
                      FieldRow(
                        title: tr('Cover size'),
                        small: true,
                        control: SizedBox(
                          width: 180,
                          child: AppSlider(
                              value: app.settings.d('grid.width').clamp(90, 420),
                              min: 90,
                              max: 420,
                              onChanged: (v) => app.settings.set('grid.width', v)),
                        ),
                      ),
                    ]),
                    if (!saved)
                      Section(title: tr('Tabs'), children: [
                        FieldRow(
                            title: tr('Show how many titles each tab holds'),
                            small: true,
                            control: AppSwitch(value: app.settings.b('lib.tabCounts'), onChanged: (v) => app.settings.set('lib.tabCounts', v))),
                      ]),
                  ]),
                ]),
              ),
            ]);
          },
        ),
      );
}

class _CategoryTabs extends StatefulWidget {
  final List<ShelfCategory> tabs;
  final ShelfCategory current;
  final _Swipe swipe;
  const _CategoryTabs(this.tabs, this.current, this.swipe, {super.key});
  @override
  State<_CategoryTabs> createState() => _CategoryTabsState();
}

class _CategoryTabsState extends State<_CategoryTabs> with SingleTickerProviderStateMixin {
  late final tab = TabController(length: widget.tabs.length, initialIndex: widget.tabs.indexOf(widget.current).clamp(0, widget.tabs.length - 1), vsync: this);

  @override
  void initState() {
    super.initState();
    widget.swipe.addListener(_follow);
  }

  void _follow() {
    final o = widget.swipe.value.clamp(-1.0, 1.0);
    if (!tab.indexIsChanging && tab.index + o >= 0 && tab.index + o <= widget.tabs.length - 1) tab.offset = o;
  }

  @override
  void didUpdateWidget(_CategoryTabs old) {
    super.didUpdateWidget(old);
    final i = widget.tabs.indexOf(widget.current);
    if (i >= 0 && i != tab.index) tab.index = i;
    _follow();
  }

  @override
  void dispose() {
    widget.swipe.removeListener(_follow);
    tab.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bar = TabBar(
              controller: tab,
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              onTap: (i) => libraryTab.value = widget.tabs[i].id,
              tabs: [
                for (final t in widget.tabs)
                  Builder(
                    builder: (c) => GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onLongPress: () {
                        haptic();
                        showActions(c, categoryActions(context, t));
                      },
                      child: Tab(text: tabLabel(t), height: 42),
                    ),
                  ),
              ],
            );
    // A fixed box: the tabs lay out again on every frame of a swipe as they follow the finger,
    // and without it that spread to the header and the list under it.
    return Row(children: [
        Expanded(child: SizedBox(height: bar.preferredSize.height, child: Align(alignment: Alignment.centerLeft, child: bar))),
        IconButton(tooltip: tr('New category'), icon: const Icon(Icons.add), onPressed: () => newCategory(context)),
      ]);
  }
}

/// Swiping sideways moves between categories: the list follows the finger, and past a quarter
/// of the width (or on a fling) the next one slides in.
class _SwipeCategories extends StatefulWidget {
  final bool enabled;
  final _Swipe swipe;
  final Selection selection;

  /// The shown category's place among [count].
  final int index, count;
  final void Function(int index) go;

  /// Category [index]'s list as it shows beside the shown one, and its rows worked out ahead.
  final Widget Function(int index) peek;
  final void Function(int index) warm;
  final Widget child;
  const _SwipeCategories(
      {required this.enabled,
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
    _at += step;
    _forget(); // its neighbours are different now
    widget.go(_at);
    widget.swipe.value = o;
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
    _from = o;
    _to = step != 0 && _canGo(step) ? step : 0;
    _settle
      ..duration = Motion.of(Motion.medium)
      ..forward(from: 0);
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
                      child: Transform.translate(offset: Offset((step - o) * _width, 0), child: _peeks[step] ??= widget.peek(_at + step)),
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

class _Swipe extends ValueNotifier<double> {
  _Swipe() : super(0);
  double width = 1;
}

/// Keeps the tabs in place while the list is swiped.
class _Unswiped extends StatelessWidget {
  final _Swipe swipe;
  final Widget child;
  const _Unswiped(this.swipe, {required this.child});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<double>(
        valueListenable: swipe,
        builder: (context, o, child) =>
            o == 0 ? child! : Transform.translate(offset: Offset(o * swipe.width, 0), child: child),
        child: child,
      );
}

/// Shown once after downloads stopped being part of the library: where they went, and a way back.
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
