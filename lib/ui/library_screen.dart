import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/blacklist.dart';
import '../core/chapter_filter.dart';
import '../core/models.dart';
import '../core/query.dart';
import '../core/shelf.dart';
import 'desktop.dart';
import 'gallery_card.dart';
import 'settings_screen.dart';
import 'shelf_ui.dart';
import 'widgets.dart';

/// The category the library shows, shared with the sidebar.
final libraryTab = ValueNotifier<String>(Shelf.allId);

/// All (unless hidden while there are categories), then the user's categories.
List<ShelfCategory> libraryTabs() {
  final cats = app.shelf.categories;
  return [if (cats.isEmpty || app.settings.b('lib.showAll')) app.shelf.all, ...cats];
}

ShelfCategory shownCategory() {
  final tabs = libraryTabs();
  return tabs.firstWhere((c) => c.id == libraryTab.value, orElse: () => tabs.first);
}

const librarySorts = {'added': 'Recently added', 'read': 'Last read', 'title': 'Title', 'artist': 'Artist', 'source': 'Source', 'unread': 'Most unread'};

/// The titles [c] picks from: Downloads › Saved lists the disk, everything else the library.
List<LibraryTitle> titlesFor(ShelfCategory c) =>
    c.id == Shelf.savedId ? savedTitles(app.shelf, app.library) : libraryTitles(app.shelf, app.library);

typedef LibraryRow = ({LibraryTitle title, int? unread});

Set<String> _languages(Gallery g) => {
      for (final l in g.language.split(', ')) if (l.isNotEmpty) l.toLowerCase(),
      for (final c in g.chapters) if (c.language.isNotEmpty) c.language.toLowerCase(),
    };

/// What category [c] lists for the text filter [query], in its order.
List<LibraryRow> libraryRows(ShelfCategory c, String query) {
  final s = app.settings, h = app.history, f = c.filter;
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
    final unread = unreadIn(t, finished: h.finishedKey, filter: s.chapterFilterFor(t.key));
    if (f['unread'] == true && unread == 0) continue;
    rows.add((title: t, unread: unread));
  }
  final last = <String, DateTime>{};
  if (c.sort == 'read') {
    for (final e in h.entries.values) {
      final k = e.gallery.seriesKey, was = last[k];
      if (was == null || e.at.isAfter(was)) last[k] = e.at;
    }
  }
  String title(LibraryRow r) => r.title.gallery.title.toLowerCase();
  String artist(LibraryRow r) => r.title.gallery.tagsIn('artist').join().toLowerCase();
  String source(LibraryRow r) => (app.sources[r.title.gallery.source]?.name ?? r.title.gallery.source).toLowerCase();
  final never = DateTime(0);
  rows.sort((a, b) => switch (c.sort) {
        'title' => title(a).compareTo(title(b)),
        'artist' => artist(a).compareTo(artist(b)),
        'source' => switch (source(a).compareTo(source(b))) { 0 => title(a).compareTo(title(b)), final x => x },
        'read' => (last[b.title.key] ?? never).compareTo(last[a.title.key] ?? never),
        'unread' => (b.unread ?? 0).compareTo(a.unread ?? 0),
        _ => b.title.added.compareTo(a.title.added),
      });
  return rows;
}

List<MenuAct> categoryActions(BuildContext context, ShelfCategory c) {
  final cats = app.shelf.categories, i = cats.indexOf(c);
  return [
    MenuAct.header(c.name),
    if (c.id == Shelf.allId)
      MenuAct('Hide this tab', cats.isEmpty ? null : () => app.settings.set('lib.showAll', false), icon: Icons.visibility_off_outlined)
    else ...[
      MenuAct('Rename…', () => renameCategory(context, c), icon: Icons.edit_outlined),
      MenuAct('Move left', i == 0 ? null : () => app.shelf.moveCategory(i, i - 1), icon: Icons.arrow_back),
      MenuAct('Move right', i == cats.length - 1 ? null : () => app.shelf.moveCategory(i, i + 1), icon: Icons.arrow_forward),
    ],
    const MenuAct.divider(),
    MenuAct('Check for new chapters', () {
      c.check = !c.check;
      app.shelf.changed(c);
    }, icon: Icons.new_releases_outlined, checked: c.check),
    MenuAct('Download new chapters', () {
      c.autoDownload = !c.autoDownload;
      app.shelf.changed(c);
    }, icon: Icons.download_outlined, checked: c.autoDownload),
    if (favoriteSources().isNotEmpty) MenuAct('Import favorites…', () => importFavoritesDialog(context, into: c), icon: Icons.favorite_outline),
    const MenuAct.divider(),
    MenuAct('New category…', () => newCategory(context), icon: Icons.add),
    MenuAct('Manage categories', () => openSettings('Library'), icon: Icons.tune),
    if (c.id != Shelf.allId) ...[
      const MenuAct.divider(),
      MenuAct('Delete', () => deleteCategory(context, c), icon: Icons.delete_outline, danger: true),
    ],
  ];
}

class LibraryScreen extends StatefulWidget {
  /// Downloads › Saved instead of the library; [switcher] goes where category tabs would.
  final bool saved;
  final Widget? switcher;
  const LibraryScreen({super.key, this.saved = false, this.switcher});
  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  String query = '';
  final selection = Selection();
  final _header = GlobalKey(), _search = FocusNode();

  // The last rows, kept until anything they come from changes: a build per scroll frame
  // shouldn't merge and sort the whole library again.
  Object? _rowsKey;
  List<LibraryRow> _rows = const [];

  @override
  void dispose() {
    selection.dispose();
    _search.dispose();
    super.dispose();
  }

  List<LibraryRow> _rowsFor(ShelfCategory c) {
    final key = (c, query, app.shelf.generation, app.library.generation, app.history.generation, app.settings.generation);
    if (key != _rowsKey) {
      _rowsKey = key;
      _rows = libraryRows(c, query);
    }
    return _rows;
  }

  List<Gallery> _picked() => [for (final r in _rows) if (selection.keys.contains(r.title.gallery.key)) r.title.gallery];

  Future<void> _deletePicked() async {
    final l = [for (final r in _rows) if (selection.keys.contains(r.title.gallery.key)) ?r.title.item];
    if (l.isEmpty) return;
    if (!await confirm(context, 'Delete ${l.length} from disk?', 'This cannot be undone.', ok: 'Delete', danger: true)) return;
    for (final i in l) {
      try {
        await app.library.delete(i);
      } catch (e) {
        if (mounted) toast(context, 'Could not delete ${i.gallery.title}: $e');
      }
    }
    selection.clear();
  }

  List<MenuAct> _filterItems(ShelfCategory c) {
    final f = c.filter;
    void set(String k, Object? v) {
      v == null ? f.remove(k) : f[k] = v;
      app.shelf.changed(c);
    }

    final all = titlesFor(c), saved = c.id == Shelf.savedId;
    final sources = {for (final t in all) t.gallery.source}.toList()..sort();
    final langs = {for (final t in all) ..._languages(t.gallery)}.toList()..sort();
    return [
      MenuAct('Unread', () => set('unread', f['unread'] == true ? null : true), icon: Icons.mark_email_unread_outlined, checked: f['unread'] == true),
      if (saved) ...[
        MenuAct('In the library', () => set('library', f['library'] == 'yes' ? null : 'yes'),
            icon: Icons.collections_bookmark_outlined, checked: f['library'] == 'yes'),
        MenuAct('Not in the library', () => set('library', f['library'] == 'no' ? null : 'no'),
            icon: Icons.bookmark_add_outlined, checked: f['library'] == 'no'),
      ] else ...[
        MenuAct('Downloaded', () => set('downloaded', f['downloaded'] == 'yes' ? null : 'yes'),
            icon: Icons.download_done, checked: f['downloaded'] == 'yes'),
        MenuAct('Not downloaded', () => set('downloaded', f['downloaded'] == 'no' ? null : 'no'),
            icon: Icons.cloud_outlined, checked: f['downloaded'] == 'no'),
      ],
      if (sources.length > 1) ...[
        const MenuAct.header('Source'),
        for (final s in sources)
          MenuAct(app.sources[s]?.name ?? (s == 'local' ? 'Local' : s), () => set('source', f['source'] == s ? null : s), checked: f['source'] == s),
      ],
      if (langs.length > 1) ...[
        const MenuAct.header('Language'),
        for (final l in langs) MenuAct(l, () => set('language', f['language'] == l ? null : l), checked: f['language'] == l),
      ],
      if (f.isNotEmpty) ...[const MenuAct.divider(), MenuAct('Clear filters', () => setAll(c), icon: Icons.filter_alt_off_outlined)],
    ];
  }

  void setAll(ShelfCategory c) {
    c.filter.clear();
    app.shelf.changed(c);
  }

  List<MenuAct> _sortItems(ShelfCategory c) => [
        for (final e in librarySorts.entries)
          MenuAct(e.value, () {
            c.sort = e.key;
            app.shelf.changed(c);
          }, checked: c.sort == e.key),
      ];

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.library, app.shelf, app.settings, app.history, libraryTab]),
        builder: (context, _) {
          final desk = isDesktop(context), saved = widget.saved;
          final tabs = libraryTabs(), c = saved ? app.shelf.saved : shownCategory();
          final rows = _rowsFor(c);
          selection.order = [for (final r in rows) r.title.gallery.key];
          final total = saved ? savedTitles(app.shelf, app.library).length : libraryCount(app.shelf);
          final filters = c.filter.length;
          final inSidebar = desk && app.settings.b('side.categories') && app.settings.s('side.mode') != 'icons' && MediaQuery.sizeOf(context).width >= 900;
          final showTabs = !saved && tabs.length > 1 && !inSidebar;
          final moved = saved ? 0 : app.shelf.movedDownloads;
          final banner = moved == 0 ? null : _MovedBanner(moved);

          final filterButton = MenuButton(Icons.filter_list, 'Filter', label: filters == 0 ? null : 'Filters: $filters', () => _filterItems(c));
          final sortButton = MenuButton(Icons.sort, 'Sort', label: librarySorts[c.sort], () => _sortItems(c));
          final tools = Row(children: [
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: SearchBox(desk ? 'Filter: text, artist:name, -tag, pages:>20' : 'Filter: text, artist:x, -tag',
                    width: 420, focus: _search, onChanged: (v) => setState(() => query = v)),
              ),
            ),
            if (!desk) const SizedBox(width: 4),
            filterButton,
            sortButton,
          ]);
          final header = desk
              ? null
              : PaneHeader(
                  key: _header,
                  child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    ?banner,
                    if (widget.switcher case final w?) Padding(padding: const EdgeInsets.only(bottom: 8), child: w),
                    if (showTabs) _CategoryTabs(tabs, c, key: ValueKey(tabs.map((t) => '${t.id}:${t.name}').join('\n'))),
                    tools,
                  ]));
          final chips = !desk || !showTabs
              ? null
              : Wrap(spacing: 6, runSpacing: 6, children: [
                  for (final t in tabs)
                    Builder(
                      builder: (b) => GestureDetector(
                        onSecondaryTapUp: (d) => showActions(b, at: d.globalPosition, categoryActions(context, t)),
                        onLongPress: () => showActions(b, categoryActions(context, t)),
                        child: ChoiceChip(label: Text(t.name), selected: t == c, onSelected: (_) => libraryTab.value = t.id),
                      ),
                    ),
                  ActionChip(avatar: const Icon(Icons.add, size: 16), label: const Text('Category'), onPressed: () => newCategory(context)),
                ]);
          Widget withHeader(Widget w) => header == null ? w : Column(children: [header, Expanded(child: w)]);
          final empty = total == 0
              ? saved
                  ? 'Nothing saved yet.\nDownloads, image folders, CBZ and ZIP files placed in\n${app.root}\nappear here.'
                  : 'Nothing here yet.\nAdd titles with the bookmark button on a gallery page, or from Downloads › Saved.'
              : query.isNotEmpty || filters > 0
                  ? 'No matches'
                  : 'Nothing in ${c.name} yet.';
          return Pane(
            title: saved ? 'Downloads' : desk && c.id != Shelf.allId ? c.name : 'Library',
            subtitle: total == 0
                ? null
                : rows.length == total && (c.id == Shelf.allId || saved)
                    ? '$total ${total == 1 ? 'title' : 'titles'}'
                    : '${rows.length} of $total',
            actions: [
              BarAction(Icons.casino_outlined, 'Random', rows.isEmpty ? null : () {
                final r = (rows.toList()..shuffle()).first.title;
                openDetail(context, r.gallery, item: r.item);
              }, iconOnly: true),
              BarAction(Icons.refresh, 'Rescan folder', app.library.scan, iconOnly: true),
              GridTools(layout: c.display, onLayout: (l) {
                c.display = l;
                app.shelf.changed(c);
              }),
            ],
            toolbar: desk
                ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    ?banner,
                    if (widget.switcher case final w?) ...[w, const SizedBox(height: 10)],
                    ?chips,
                    if (chips != null) const SizedBox(height: 10),
                    tools,
                  ])
                : tools,
            header: header == null ? null : _header,
            compact: [
              BarAction(Icons.search, 'Filter', () => revealHeader(_header, _search), iconOnly: true),
              // "Downloads" is a longer title: on a phone's folded bar, the sort icon would sit on it.
              if (!saved) MenuButton(Icons.sort, 'Sort: ${librarySorts[c.sort]}', () => _sortItems(c)),
            ],
            body: GridLayout(
              layout: c.display,
              child: app.library.scanning && rows.isEmpty
                  ? withHeader(const Center(child: CircularProgressIndicator()))
                  : rows.isEmpty
                      ? withHeader(EmptyState(Icons.collections_bookmark_outlined, empty,
                          action: filters > 0 ? OutlinedButton(onPressed: () => setAll(c), child: const Text('Clear filters')) : null))
                      : SelectionScope(
                          selection: selection,
                          actions: (b) {
                            final picked = _picked();
                            final outside = [for (final g in picked) if (!app.shelf.contains(g)) g];
                            return [
                              if (saved && outside.isNotEmpty)
                                BarAction(Icons.bookmark_add_outlined, 'Add to library', () async {
                                  await addToLibrary(b, outside);
                                  selection.clear();
                                })
                              else
                                BarAction(Icons.label_outline, 'Categories', () => changeCategories(b, picked)),
                              if (picked.any(app.shelf.contains))
                                BarAction(Icons.bookmark_remove_outlined, 'Remove', () async {
                                  await removeFromLibrary(b, [for (final g in picked) if (app.shelf.contains(g)) g]);
                                  selection.clear();
                                }),
                              if (picked.any((g) => savedFor(g) != null)) BarAction(Icons.delete_outline, 'Delete', _deletePicked),
                            ];
                          },
                          child: ListenableBuilder(
                            listenable: selection,
                            builder: (_, _) => GalleryGrid(
                                rows.length,
                                (i) => GalleryCard(rows[i].title.gallery,
                                    key: ValueKey(rows[i].title.key),
                                    where: 'library',
                                    markKept: saved,
                                    item: rows[i].title.item,
                                    unread: rows[i].unread,
                                    selection: selection),
                                header: header),
                          ),
                        ),
            ),
          );
        },
      );
}

class _CategoryTabs extends StatefulWidget {
  final List<ShelfCategory> tabs;
  final ShelfCategory current;
  const _CategoryTabs(this.tabs, this.current, {super.key});
  @override
  State<_CategoryTabs> createState() => _CategoryTabsState();
}

class _CategoryTabsState extends State<_CategoryTabs> with SingleTickerProviderStateMixin {
  late final tab = TabController(length: widget.tabs.length, initialIndex: widget.tabs.indexOf(widget.current).clamp(0, widget.tabs.length - 1), vsync: this);

  @override
  void didUpdateWidget(_CategoryTabs old) {
    super.didUpdateWidget(old);
    final i = widget.tabs.indexOf(widget.current);
    if (i >= 0 && i != tab.index) tab.index = i;
  }

  @override
  void dispose() {
    tab.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TabBar(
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
                child: Tab(text: t.name, height: 42),
              ),
            ),
        ],
      );
}

/// Once, after downloads stopped being part of the library: where they went, and a way back.
class _MovedBanner extends StatelessWidget {
  final int count;
  const _MovedBanner(this.count);

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), text = Theme.of(context).textTheme;
    final them = count == 1 ? 'Your download is' : 'Your $count downloads are';
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: p.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10), side: p.side),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 6),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('$them now in Downloads › Saved. The library holds what you add to it.', style: text.bodyMedium),
            Wrap(alignment: WrapAlignment.end, children: [
              TextButton(onPressed: () => app.shelf.movedDownloads = 0, child: const Text('OK')),
              TextButton(
                onPressed: () {
                  app.shelf.addAll([for (final i in notInLibrary(app.shelf, app.library)) i.gallery]);
                  app.shelf.movedDownloads = 0;
                },
                child: Text(count == 1 ? 'Add it to the library' : 'Add them to the library'),
              ),
            ]),
          ]),
        ),
      ),
    );
  }
}
