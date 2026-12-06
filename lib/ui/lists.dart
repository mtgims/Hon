import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/blacklist.dart';
import '../core/downloads.dart';
import '../core/library.dart';
import '../core/query.dart';
import '../core/settings.dart';
import '../sources/source.dart';
import 'desktop.dart';
import 'feed.dart';
import 'gallery_card.dart';
import 'search_screen.dart';
import 'settings_screen.dart';
import 'shell.dart';
import 'widgets.dart';

/// Selected home tab, shared with the sidebar.
final homeTab = ValueNotifier<int>(0);

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final visited = <int>{};

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.settings, homeTab, app.extensions]),
        builder: (context, _) {
          final tabs = app.settings.tabs;
          void edit() => openSettings('Home tabs');
          if (app.sources.isEmpty) return Pane(title: 'Home', body: noSources);
          if (tabs.isEmpty) {
            return Pane(
              title: 'Home',
              body: EmptyState(Icons.tab, 'No home tabs yet.', action: FilledButton(onPressed: edit, child: const Text('Add tabs'))),
            );
          }
          if (homeTab.value >= tabs.length) homeTab.value = tabs.length - 1;
          final at = homeTab.value;
          final desk = isDesktop(context);
          if (!desk) return _TouchHome(tabs, key: ValueKey(tabs.length));
          visited.add(at);
          final t = tabs[at];
          final inSidebar = app.settings.b('side.feeds') && app.settings.s('side.mode') != 'icons' && MediaQuery.sizeOf(context).width >= 900;
          return Pane(
            title: t.name,
            subtitle: describe(t),
            actions: [
              BarAction(Icons.edit_outlined, 'Edit tab', () async {
                final r = await editQuery(context, t, withName: true);
                if (r != null) app.settings.tabs = [...tabs]..[at] = r;
              }),
              BarAction(Icons.refresh, 'Refresh (F5)', () => refreshSignal.value++, iconOnly: true),
              const GridTools(),
            ],
            toolbar: inSidebar
                ? null
                : Align(
                    alignment: Alignment.centerLeft,
                    child: Wrap(spacing: 6, runSpacing: 6, children: [
                      for (final (i, x) in tabs.indexed)
                        ChoiceChip(label: Text(x.name), selected: i == at, onSelected: (_) => homeTab.value = i),
                      ActionChip(avatar: const Icon(Icons.edit_outlined, size: 16), label: const Text('Tabs'), onPressed: edit),
                    ]),
                  ),
            body: IndexedStack(
              index: at,
              children: [
                for (final (i, x) in tabs.indexed)
                  visited.contains(i)
                      ? TickerMode(
                          enabled: i == at && TickerMode.valuesOf(context).enabled,
                          child: feedFor(x, key: ValueKey('${x.source}${x.query.toJson()}')))
                      : const SizedBox(),
              ],
            ),
          );
        },
      );
}

List<MenuAct> homeTabActions(BuildContext context, int i) {
  final s = app.settings, tabs = s.tabs, t = tabs[i];
  void move(int d) {
    s.tabs = [...tabs]
      ..removeAt(i)
      ..insert(i + d, t);
    if (homeTab.value == i) homeTab.value = i + d;
  }

  return [
    MenuAct.header(t.name),
    MenuAct('Edit', () async {
      final r = await editQuery(context, t, withName: true);
      if (r != null) s.tabs = [...tabs]..[i] = r;
    }, icon: Icons.edit_outlined),
    MenuAct('Open in Search', () => searchFor(t), icon: Icons.search),
    MenuAct('Duplicate', () => s.tabs = [...tabs]..insert(i + 1, FeedTab.fromJson(t.toJson())..name = '${t.name} copy'), icon: Icons.copy),
    MenuAct('Move left', i == 0 ? null : () => move(-1), icon: Icons.arrow_back),
    MenuAct('Move right', i == tabs.length - 1 ? null : () => move(1), icon: Icons.arrow_forward),
    const MenuAct.divider(),
    MenuAct('Remove', () {
      s.tabs = [...tabs]..removeAt(i);
      toast(context, '"${t.name}" removed', undo: () => s.tabs = tabs);
    }, icon: Icons.delete_outline, danger: true),
  ];
}

class _TouchHome extends StatefulWidget {
  final List<FeedTab> tabs;
  const _TouchHome(this.tabs, {super.key});
  @override
  State<_TouchHome> createState() => _TouchHomeState();
}

class _TouchHomeState extends State<_TouchHome> with SingleTickerProviderStateMixin {
  late final tab = TabController(length: widget.tabs.length, initialIndex: homeTab.value, vsync: this);

  @override
  void initState() {
    super.initState();
    tab.addListener(_moved);
    homeTab.addListener(_asked);
  }

  @override
  void dispose() {
    homeTab.removeListener(_asked);
    tab.dispose();
    super.dispose();
  }

  void _moved() {
    if (tab.indexIsChanging || homeTab.value == tab.index) return;
    barsShown.value = true;
    homeTab.value = tab.index;
  }

  void _asked() {
    if (homeTab.value < tab.length && homeTab.value != tab.index && !tab.indexIsChanging) tab.index = homeTab.value;
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), s = app.settings, tabs = widget.tabs;
    Widget more() => MenuButton(Icons.more_vert, 'Options', () => [
          MenuAct('Refresh', () => refreshSignal.value++, icon: Icons.refresh),
          ...layoutActions(),
          const MenuAct.divider(),
          MenuAct('Add a tab', () async {
            final r = await editQuery(context, FeedTab('New tab', searchSource, SearchQuery()), withName: true);
            if (r == null) return;
            homeTab.value = tabs.length;
            s.tabs = [...tabs, r];
          }, icon: Icons.add),
          MenuAct('Customize tabs', () => openSettings('Home tabs'), icon: Icons.tab),
        ]);
    final bar = TabBar(
      controller: tab,
      isScrollable: true,
      tabAlignment: TabAlignment.start,
      onTap: (i) => tab.indexIsChanging ? homeTab.value = i : topSignal.value++,
      tabs: [
        for (final (i, t) in tabs.indexed)
          Builder(builder: (c) => GestureDetector(
            behavior: HitTestBehavior.opaque,
            onLongPress: () {
              haptic();
              showActions(c, homeTabActions(context, i));
            },
            child: Tab(text: t.name, height: 42),
          )),
      ],
    );
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(children: [
          if (s.b('nav.search'))
            HidingBar(
              top: true,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 8, 2),
                child: Row(children: [
                  Expanded(
                    child: Material(
                      color: p.s.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(24),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () {
                          nav.go('search');
                          searchFocusRequest.value++;
                        },
                        child: SizedBox(
                          height: 46,
                          child: Row(children: [
                            const SizedBox(width: 16),
                            Icon(Icons.search, size: 21, color: p.muted),
                            const SizedBox(width: 12),
                            Expanded(
                                child: Text('Search ${app.sources[searchSource]?.name ?? ''}',
                                    maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: p.muted, fontSize: 15))),
                          ]),
                        ),
                      ),
                    ),
                  ),
                  more(),
                ]),
              ),
            ),
          Row(children: [Expanded(child: bar), if (!s.b('nav.search')) more()]),
          Expanded(
            child: ListenableBuilder(
              listenable: homeTab,
              builder: (context, _) => TabBarView(controller: tab, children: [
                for (final (i, t) in tabs.indexed)
                  TickerMode(
                      enabled: i == homeTab.value && TickerMode.valuesOf(context).enabled,
                      child: feedFor(t, key: ValueKey('${t.source}${t.query.toJson()}'))),
              ]),
            ),
          ),
        ]),
      ),
    );
  }
}

class FavoritesScreen extends StatefulWidget {
  const FavoritesScreen({super.key});
  @override
  State<FavoritesScreen> createState() => _FavoritesScreenState();
}

class _FavoritesScreenState extends State<FavoritesScreen> {
  final _header = GlobalKey(), _search = FocusNode();
  String source = '', query = '', folder = '';
  String? progress;
  bool cancel = false;
  List<FavoriteFolder> folders = const [];
  String? _foldersOf;

  @override
  void initState() {
    super.initState();
    refreshSignal.addListener(_reloadFolders);
  }

  @override
  void dispose() {
    refreshSignal.removeListener(_reloadFolders);
    _search.dispose();
    super.dispose();
  }

  void _reloadFolders() => setState(() => _foldersOf = null);

  void _loadFolders(Source s) {
    final key = '${s.id} ${s.signedIn}';
    if (_foldersOf == key) return;
    _foldersOf = key;
    folders = const [];
    if (!s.signedIn || !s.hasFavoriteFolders) return;
    s.favoriteFolders().then((l) {
      if (mounted && _foldersOf == key) setState(() => folders = l);
    }, onError: (Object e) {
      if (mounted) toast(context, '$e');
    });
  }

  Future<void> _downloadAll() async {
    final s = app.sources[source];
    if (s == null) return;
    setState(() {
      cancel = false;
      progress = 'Reading favorites…';
    });
    try {
      final (seen, queued) = await app.downloads.syncFavorites(s,
          query: query,
          folder: folder,
          cancelled: () => cancel || !mounted,
          onProgress: (a, b) => mounted ? setState(() => progress = b == null ? '$a found…' : '$a found, $b queued…') : null);
      if (mounted) {
        toast(context, cancel && queued == 0 ? 'Stopped after $seen favorites, nothing queued' : '$seen favorites, $queued new downloads queued');
      }
    } catch (e) {
      if (mounted) toast(context, '$e');
    }
    if (mounted) setState(() => progress = null);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.secrets, app.extensions]),
        builder: (context, _) {
          final all = [...app.sources.values.where((x) => x.hasFavorites)];
          if (all.isEmpty) {
            return Pane(
                title: 'Favorites',
                body: EmptyState(Icons.favorite_border, 'No source with favorites yet.\nExtensions for sites with accounts bring your favorites here.',
                    action: FilledButton.tonal(onPressed: () => openSettings('Extensions'), child: const Text('Add extensions'))));
          }
          if (!all.any((x) => x.id == source)) source = all.first.id;
          final s = app.sources[source]!;
          _loadFolders(s);
          if (folder.isNotEmpty && folders.isNotEmpty && !folders.any((f) => f.id == folder)) folder = '';
          final folderName = folders.where((f) => f.id == folder).firstOrNull?.name;
          void pick(String id) => setState(() {
                source = id;
                folder = '';
              });
          List<MenuAct> folderItems() => [
                MenuAct('All folders', () => setState(() => folder = ''), checked: folder.isEmpty),
                for (final f in folders)
                  MenuAct(f.name, () => setState(() => folder = f.id), checked: f.id == folder, hint: f.count > 0 ? '${f.count}' : ''),
              ];
          final tools = Wrap(spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            SizedBox(
              width: isDesktop(context) ? null : double.infinity,
              child: SegmentedButton<String>(
                showSelectedIcon: false,
                segments: [for (final x in all) ButtonSegment(value: x.id, label: Text(x.name))],
                selected: {source},
                onSelectionChanged: (v) => pick(v.first),
              ),
            ),
            if (s.signedIn) SearchBox('Search favorites', focus: _search, onSubmitted: (v) => setState(() => query = v.trim())),
            if (s.signedIn && folders.isNotEmpty)
              MenuButton(Icons.folder_outlined, 'Folder', label: folderName ?? 'All folders', pill: true, folderItems),
          ]);
          final header = isDesktop(context) ? null : PaneHeader(key: _header, child: tools);
          return Pane(
            title: 'Favorites',
            subtitle: s.signedIn ? null : 'Not connected',
            actions: [
              if (s.signedIn) ...[
                BarAction(Icons.refresh, 'Refresh (F5)', () => refreshSignal.value++, iconOnly: true),
                const GridTools(),
              ],
            ],
            fab: s.signedIn && progress == null
                ? PaneButton(Icons.download, query.isEmpty && folder.isEmpty ? 'Download all' : 'Download these', _downloadAll)
                : null,
            toolbar: tools,
            header: header == null ? null : _header,
            compact: [
              if (s.signedIn) BarAction(Icons.search, 'Search favorites', () => revealHeader(_header, _search), iconOnly: true),
              if (s.signedIn && folders.isNotEmpty) MenuButton(Icons.folder_outlined, folderName ?? 'All folders', folderItems),
              if (all.length > 1)
                MenuButton(Icons.swap_horiz, s.name, () => [for (final x in all) MenuAct(x.name, () => pick(x.id), checked: x.id == source)]),
            ],
            body: Column(children: [
              if (progress != null)
                Material(
                  color: Palette(context).s.secondaryContainer,
                  child: ListTile(
                    leading: const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.5)),
                    title: WaitingText(progress!, s),
                    trailing: TextButton(onPressed: () => cancel = true, child: const Text('Stop')),
                  ),
                ),
              Expanded(
                child: s.signedIn
                    ? Feed((c) => s.favorites(cursor: c, query: query, folder: folder),
                        key: ValueKey('$source $folder $query'), where: 'favorites', header: header)
                    : Column(children: [
                        ?header,
                        Expanded(child: EmptyState(Icons.favorite_border, 'Sign in to ${s.name} to see and download your favorites.')),
                      ]),
              ),
            ]),
          );
        },
      );
}

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key});
  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  String query = '', sort = 'added';
  final selection = Selection();
  final _header = GlobalKey(), _search = FocusNode();

  @override
  void dispose() {
    selection.dispose();
    _search.dispose();
    super.dispose();
  }

  Future<void> _deletePicked() async {
    final l = [for (final i in app.library.items) if (selection.keys.contains(i.gallery.key)) i];
    if (!await confirm(context, 'Delete ${l.length} galleries from disk?', 'This cannot be undone.', ok: 'Delete', danger: true)) return;
    for (final i in l) {
      try {
        await app.library.delete(i);
      } catch (e) {
        if (mounted) toast(context, 'Could not delete ${i.gallery.title}: $e');
      }
    }
    selection.clear();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.library, app.settings]),
        builder: (context, _) {
          final l = [
            for (final i in app.library.items)
              if (matchesLocal(i.gallery, query) && app.settings.verdict(i.gallery, 'library').action != BlAction.hide) i
          ];
          String artist(LibraryItem i) => i.gallery.tagsIn('artist').join();
          l.sort((a, b) => switch (sort) {
                'title' => a.gallery.title.toLowerCase().compareTo(b.gallery.title.toLowerCase()),
                'artist' => artist(a).compareTo(artist(b)),
                'pages' => b.gallery.pages.compareTo(a.gallery.pages),
                _ => b.added.compareTo(a.added),
              });
          selection.order = [for (final i in l) i.gallery.key];
          const sorts = {'added': 'Recently added', 'title': 'Title', 'artist': 'Artist', 'pages': 'Most pages'};
          final all = app.library.items.length;
          List<MenuAct> sortItems() => [
                for (final e in sorts.entries) MenuAct(e.value, () => setState(() => sort = e.key), checked: sort == e.key),
              ];
          final tools = Row(children: [
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: SearchBox(isDesktop(context) ? 'Filter: text, artist:name, -tag, pages:>20' : 'Filter: text, artist:x, -tag',
                    width: 420, focus: _search, onChanged: (v) => setState(() => query = v)),
              ),
            ),
            if (!isDesktop(context)) const SizedBox(width: 4),
            MenuButton(Icons.sort, 'Sort', label: sorts[sort], sortItems),
          ]);
          final header = isDesktop(context) ? null : PaneHeader(key: _header, child: tools);
          Widget withHeader(Widget w) => header == null ? w : Column(children: [header, Expanded(child: w)]);
          return Pane(
            title: 'Library',
            subtitle: all == 0 ? null : query.isEmpty ? '$all saved' : '${l.length} of $all',
            actions: [
              BarAction(Icons.casino_outlined, 'Random', l.isEmpty ? null : () {
                final i = (l.toList()..shuffle()).first;
                openDetail(context, i.gallery, item: i);
              }, iconOnly: true),
              BarAction(Icons.refresh, 'Rescan folder', app.library.scan, iconOnly: true),
              const GridTools(),
            ],
            toolbar: tools,
            header: header == null ? null : _header,
            compact: [
              BarAction(Icons.search, 'Filter', () => revealHeader(_header, _search), iconOnly: true),
              MenuButton(Icons.sort, 'Sort: ${sorts[sort]}', sortItems),
            ],
            body: app.library.scanning && l.isEmpty
                ? withHeader(const Center(child: CircularProgressIndicator()))
                : l.isEmpty
                    ? withHeader(EmptyState(Icons.photo_library_outlined,
                        all == 0
                            ? 'Nothing saved yet.\nDownloads, image folders, CBZ and ZIP files placed in\n${app.root}\nappear here.'
                            : 'No matches'))
                    : SelectionScope(
                        selection: selection,
                        actions: (_) => [BarAction(Icons.delete_outline, 'Delete', _deletePicked)],
                        child: ListenableBuilder(
                          listenable: selection,
                          builder: (_, _) => GalleryGrid(
                              l.length,
                              (i) => GalleryCard(l[i].gallery, key: ValueKey(l[i].path), where: 'library', item: l[i], selection: selection),
                              header: header),
                        ),
                      ),
          );
        },
      );
}

class HistoryScreen extends StatelessWidget {
  const HistoryScreen({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.history, app.settings, app.library]),
        builder: (context, _) {
          final l = app.history.sorted;
          return Pane(
            title: 'History',
            subtitle: l.isEmpty ? null : l.length == 1 ? '1 gallery' : '${l.length} galleries',
            actions: [
              if (l.isNotEmpty)
                BarAction(Icons.delete_sweep_outlined, 'Clear history', () async {
                  if (await confirm(context, 'Clear history?', 'Reading positions and chapters marked read are removed too.', ok: 'Clear', danger: true)) app.history.clear();
                }),
              const GridTools(),
            ],
            body: l.isEmpty
                ? EmptyState(Icons.history, app.settings.b('priv.history') ? 'Nothing read yet' : 'History is turned off in Settings › Privacy')
                : GalleryGrid(l.length, (i) {
                    final g = l[i].gallery;
                    return GalleryCard(g, key: ValueKey(g.key), where: 'none', item: app.library.byKey[g.key], note: 'p. ${l[i].page + 1} / ${g.pages}', extra: [
                      MenuAct('Remove from history', () {
                        final e = app.history.remove(g.key);
                        if (e != null) toast(context, 'Removed from history', undo: () => app.history.restore(e));
                      }, icon: Icons.history_toggle_off),
                    ]);
                  }),
          );
        },
      );
}

/// Empties the queue of everything not finished, after asking. Saved galleries stay.
Future<void> cancelAllDownloads(BuildContext? c) async {
  c ??= nav.keys[nav.current]?.currentContext;
  final n = app.downloads.tasks.where((t) => t.status != DlStatus.done).length;
  if (c == null || n == 0) return;
  final ok = await confirm(c, 'Cancel $n ${n == 1 ? 'download' : 'downloads'}?',
      'Waiting, paused and failed downloads leave the list. What is already in your library stays.',
      ok: 'Cancel all', danger: true);
  if (ok) app.downloads.cancelUnfinished();
}

class DownloadsScreen extends StatefulWidget {
  const DownloadsScreen({super.key});
  @override
  State<DownloadsScreen> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends State<DownloadsScreen> {
  String show = 'all';
  final _header = GlobalKey();

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: app.downloads,
        builder: (context, _) {
          final d = app.downloads, p = Palette(context), text = Theme.of(context).textTheme;
          bool open(DlTask t) => t.status == DlStatus.queued || t.status == DlStatus.running || t.status == DlStatus.paused;
          final filters = <String, (String, bool Function(DlTask))>{
            'all': ('All', (_) => true),
            'open': ('In progress', open),
            'failed': ('Failed', (t) => t.status == DlStatus.failed),
            'done': ('Finished', (t) => t.status == DlStatus.done),
          };
          final l = d.tasks.where(filters[show]!.$2).toList();
          final failed = d.tasks.any((t) => t.status == DlStatus.failed), finished = d.tasks.any((t) => t.status == DlStatus.done);
          final unfinished = d.tasks.any((t) => t.status != DlStatus.done);
          final tools = Align(
            alignment: Alignment.centerLeft,
            child: ChipRow([
              for (final f in filters.entries)
                ChoiceChip(
                  label: Text('${f.value.$1}  ${d.tasks.where(f.value.$2).length}'),
                  selected: show == f.key,
                  onSelected: (_) => setState(() => show = f.key),
                ),
            ]),
          );
          final header = isDesktop(context) ? null : PaneHeader(key: _header, child: tools);
          final off = header == null ? 0 : 1, edge = isDesktop(context) ? 24.0 : 12.0;
          return Pane(
            title: 'Downloads',
            subtitle: d.paused ? 'Paused' : null,
            actions: [
              BarAction(d.paused ? Icons.play_arrow : Icons.pause, d.paused ? 'Resume all' : 'Pause all', () => d.setPaused(!d.paused)),
              if (isDesktop(context)) ...[
                BarAction(Icons.replay, 'Retry failed', failed ? d.retryFailed : null),
                BarAction(Icons.cleaning_services_outlined, 'Clear finished', finished ? d.clearDone : null),
                BarAction(Icons.cancel_outlined, 'Cancel all', unfinished ? () => cancelAllDownloads(context) : null),
              ] else
                // A phone's bar has no room for each one beside the title.
                MenuButton(Icons.more_horiz, 'More', () => [
                      MenuAct('Retry failed', failed ? d.retryFailed : null, icon: Icons.replay),
                      MenuAct('Clear finished', finished ? d.clearDone : null, icon: Icons.cleaning_services_outlined),
                      MenuAct('Cancel all…', unfinished ? () => cancelAllDownloads(context) : null, icon: Icons.cancel_outlined, danger: true),
                    ]),
            ],
            toolbar: tools,
            header: header == null ? null : _header,
            compact: [
              MenuButton(Icons.filter_list, 'Show: ${filters[show]!.$1}', () => [
                    for (final f in filters.entries) MenuAct(f.value.$1, () => setState(() => show = f.key), checked: show == f.key),
                  ]),
            ],
            body: l.isEmpty
                ? Column(children: [?header, const Expanded(child: EmptyState(Icons.download_outlined, 'No downloads here'))])
                : ListView.separated(
                    padding: withBarRoom(context, EdgeInsets.only(top: header == null ? edge : 0, bottom: edge)),
                    itemCount: l.length + off,
                    separatorBuilder: (_, i) => SizedBox(height: i < off ? 0 : 8),
                    itemBuilder: (_, at) {
                      if (at < off) return header!;
                      final t = l[at - off], total = t.gallery.pages;
                      final (icon, color, label) = switch (t.status) {
                        DlStatus.running => (Icons.downloading, p.s.primary, '${t.done} of $total pages'),
                        DlStatus.queued => (Icons.schedule, p.muted, 'Waiting'),
                        DlStatus.paused => (Icons.pause_circle_outline, p.muted, 'Paused'),
                        DlStatus.failed => (Icons.error_outline, p.s.error, t.error.isEmpty ? 'Failed' : t.error),
                        DlStatus.done => (Icons.check_circle_outline, p.s.primary, '$total pages saved'),
                      };
                      return Padding(padding: EdgeInsets.symmetric(horizontal: edge), child: Builder(builder: (row) => Material(
                        color: p.card,
                        clipBehavior: Clip.antiAlias,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10), side: p.side),
                        child: InkWell(
                          onTap: () => openDetail(context, t.gallery),
                          onLongPress: isDesktop(context) ? null : () {
                            haptic();
                            showGalleryMenu(row, t.gallery);
                          },
                          onSecondaryTapUp: (e) => showGalleryMenu(context, t.gallery, at: e.globalPosition),
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
                            child: Row(children: [
                              Icon(icon, color: color),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                  Text(displayTitle(t.gallery), maxLines: isDesktop(context) ? 1 : 2, overflow: TextOverflow.ellipsis,
                                      style: text.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
                                  const SizedBox(height: 3),
                                  Text('${app.sources[t.gallery.source]?.name ?? ''}  ·  $label', maxLines: 2, overflow: TextOverflow.ellipsis,
                                      style: text.bodySmall?.copyWith(color: t.status == DlStatus.failed ? p.s.error : p.muted)),
                                  if (t.status == DlStatus.running)
                                    Padding(
                                        padding: const EdgeInsets.only(top: 7, right: 8),
                                        child: LinearProgressIndicator(value: total > 0 ? t.done / total : null, minHeight: 5, borderRadius: BorderRadius.circular(3))),
                                ]),
                              ),
                              const SizedBox(width: 8),
                              if (t.status == DlStatus.running || t.status == DlStatus.queued)
                                IconButton(tooltip: 'Pause', icon: const Icon(Icons.pause, size: 20), onPressed: () => d.pause(t)),
                              if (t.status == DlStatus.paused || t.status == DlStatus.failed)
                                IconButton(tooltip: 'Resume', icon: const Icon(Icons.play_arrow, size: 20), onPressed: () => d.resume(t)),
                              if (t.status == DlStatus.done && app.library.byKey.containsKey(t.gallery.key))
                                IconButton(
                                    tooltip: 'Read',
                                    icon: const Icon(Icons.menu_book, size: 20),
                                    onPressed: () => openReader(context, t.gallery, item: app.library.byKey[t.gallery.key])),
                              IconButton(tooltip: 'Remove from list', icon: const Icon(Icons.close, size: 20), onPressed: () => d.remove(t)),
                            ]),
                          ),
                        ),
                      )));
                    },
                  ),
          );
        },
      );
}

