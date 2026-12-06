import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/downloads.dart';
import '../core/query.dart';
import '../core/settings.dart';
import '../core/shelf.dart';
import '../sources/source.dart';
import 'desktop.dart';
import 'browse.dart';
import 'feed.dart';
import 'gallery_card.dart';
import 'library_screen.dart';
import 'search_screen.dart';
import 'settings_screen.dart';
import 'shelf_ui.dart';
import 'shell.dart';
import 'widgets.dart';

/// Selected Browse tab, shared with the sidebar: an index into the user's tabs, or
/// [sourcesTab].
final homeTab = ValueNotifier<int>(sourcesTab);
const sourcesTab = -1;

/// Browse's tabs in the order shown: the user's (by index) and [sourcesTab] where
/// `browse.sources` puts it.
List<int> browseTabs() {
  final n = app.settings.tabs.length, place = app.settings.s('browse.sources');
  return [
    if (place == 'first') sourcesTab,
    for (var i = 0; i < n; i++) i,
    if (place == 'last') sourcesTab,
  ];
}

/// The tab Browse shows: [homeTab] when it still exists, else the first one.
int shownBrowseTab() {
  final l = browseTabs();
  return l.contains(homeTab.value) ? homeTab.value : l.firstOrNull ?? 0;
}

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
          void edit() => openSettings('Browse tabs');
          if (app.sources.isEmpty) return const Pane(title: 'Browse', body: NoSources());
          final order = browseTabs();
          if (order.isEmpty) {
            return Pane(
              title: 'Browse',
              body: EmptyState(Icons.tab, 'No Browse tabs yet.', action: FilledButton(onPressed: edit, child: const Text('Add tabs'))),
            );
          }
          final at = shownBrowseTab();
          final desk = isDesktop(context);
          if (!desk) return _TouchHome(tabs, order, key: ValueKey('${tabs.length} ${order.first}'));
          visited.add(at);
          final inSidebar = app.settings.b('side.feeds') && app.settings.s('side.mode') != 'icons' && MediaQuery.sizeOf(context).width >= 900;
          final chips = inSidebar
              ? null
              : Align(
                  alignment: Alignment.centerLeft,
                  child: Wrap(spacing: 6, runSpacing: 6, children: [
                    for (final i in order)
                      ChoiceChip(
                          label: Text(i == sourcesTab ? 'Sources' : tabs[i].name), selected: i == at, onSelected: (_) => homeTab.value = i),
                    ActionChip(avatar: const Icon(Icons.edit_outlined, size: 16), label: const Text('Tabs'), onPressed: edit),
                  ]),
                );
          final body = IndexedStack(
            index: order.indexOf(at),
            children: [
              for (final i in order)
                !visited.contains(i)
                    ? const SizedBox()
                    : i == sourcesTab
                        ? const SourcesView()
                        : TickerMode(
                            enabled: i == at && TickerMode.valuesOf(context).enabled,
                            child: feedFor(tabs[i], key: ValueKey('${tabs[i].source}${tabs[i].query.toJson()}'))),
            ],
          );
          if (at == sourcesTab) return Pane(title: 'Sources', toolbar: chips, body: body);
          final t = tabs[at];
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
            toolbar: chips,
            body: body,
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

  /// [browseTabs], in order.
  final List<int> order;
  const _TouchHome(this.tabs, this.order, {super.key});
  @override
  State<_TouchHome> createState() => _TouchHomeState();
}

class _TouchHomeState extends State<_TouchHome> with SingleTickerProviderStateMixin {
  late final tab = TabController(length: widget.order.length, initialIndex: widget.order.indexOf(shownBrowseTab()), vsync: this);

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
    if (tab.indexIsChanging || homeTab.value == widget.order[tab.index]) return;
    barsShown.value = true;
    homeTab.value = widget.order[tab.index];
  }

  void _asked() {
    final i = widget.order.indexOf(homeTab.value);
    if (i >= 0 && i != tab.index && !tab.indexIsChanging) tab.index = i;
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), s = app.settings, tabs = widget.tabs, order = widget.order;
    Widget more() => MenuButton(Icons.more_vert, 'Options', () => [
          MenuAct('Refresh', () => refreshSignal.value++, icon: Icons.refresh),
          ...layoutActions(),
          const MenuAct.divider(),
          MenuAct('Add a tab', () async {
            final r = await editQuery(context, FeedTab('New tab', searchSource, SearchQuery()), withName: true);
            if (r == null) return;
            s.tabs = [...tabs, r];
            homeTab.value = tabs.length;
          }, icon: Icons.add),
          MenuAct('Customize tabs', () => openSettings('Browse tabs'), icon: Icons.tab),
        ]);
    final bar = TabBar(
      controller: tab,
      isScrollable: true,
      tabAlignment: TabAlignment.start,
      onTap: (i) => tab.indexIsChanging ? homeTab.value = order[i] : topSignal.value++,
      tabs: [
        for (final i in order)
          if (i == sourcesTab)
            const Tab(text: 'Sources', height: 42)
          else
            Builder(builder: (c) => GestureDetector(
              behavior: HitTestBehavior.opaque,
              onLongPress: () {
                haptic();
                showActions(c, homeTabActions(context, i));
              },
              child: Tab(text: tabs[i].name, height: 42),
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
                                child: Text('Search $searchTargetName',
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
                for (final i in order)
                  i == sourcesTab
                      ? const SourcesView()
                      : TickerMode(
                          enabled: i == homeTab.value && TickerMode.valuesOf(context).enabled,
                          child: feedFor(tabs[i], key: ValueKey('${tabs[i].source}${tabs[i].query.toJson()}'))),
              ]),
            ),
          ),
        ]),
      ),
    );
  }
}

class FavoritesScreen extends StatefulWidget {
  /// Only this source's, opened from its page; null: the Favorites section, every source.
  final String? source;
  const FavoritesScreen({super.key, this.source});
  @override
  State<FavoritesScreen> createState() => _FavoritesScreenState();
}

class _FavoritesScreenState extends State<FavoritesScreen> {
  final _header = GlobalKey(), _search = FocusNode();
  late String source = widget.source ?? '';
  String query = '', folder = '';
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
          onQueued: app.keepDownload,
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
          final one = widget.source != null;
          final all = [...app.sources.values.where((x) => x.hasFavorites && (!one || x.id == widget.source))];
          void Function()? back = one ? () => Navigator.of(context).maybePop() : null;
          if (all.isEmpty) {
            return Pane(
                title: 'Favorites',
                onBack: back,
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
            if (!one) SizedBox(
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
            subtitle: switch ([if (one) s.name, if (!s.signedIn) 'Not connected'].join(' · ')) { '' => null, final x => x },
            onBack: back,
            actions: [
              if (s.signedIn) ...[
                // Touch bars have no room; there it is in the library's tab menu and Settings › Library.
                if (isDesktop(context))
                  BarAction(Icons.bookmark_add_outlined, 'Add to library…', () => importFavoritesDialog(context, from: s, folder: folder), iconOnly: true),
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

/// What Downloads shows: `queue` or `saved`; null until first opened, then the queue while
/// something is downloading, else what is saved.
final downloadsView = ValueNotifier<String?>(null);

/// Downloads: the queue, and everything saved on disk (in the library or not).
class DownloadsScreen extends StatefulWidget {
  const DownloadsScreen({super.key});
  @override
  State<DownloadsScreen> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends State<DownloadsScreen> {
  @override
  void initState() {
    super.initState();
    // Decided once: the view must not jump to Saved when the queue empties under the user.
    downloadsView.value ??= app.downloads.tasks.any((t) => t.status != DlStatus.done) ? 'queue' : 'saved';
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: downloadsView,
        builder: (context, _) {
          final view = downloadsView.value ?? 'queue';
          final switcher = ListenableBuilder(
            listenable: Listenable.merge([app.downloads, app.library]),
            builder: (context, _) {
              final queued = app.downloads.tasks.where((t) => t.status != DlStatus.done).length;
              // Full width on a phone; elsewhere a compact switch, not a bar across the page.
              final wide = MediaQuery.sizeOf(context).width >= 600;
              return Align(
                alignment: Alignment.centerLeft,
                child: SizedBox(
                width: wide ? 360 : double.infinity,
                child: SegmentedButton<String>(
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(value: 'queue', label: Text(queued == 0 ? 'Queue' : 'Queue  $queued')),
                    ButtonSegment(value: 'saved', label: Text('Saved  ${savedTitles(app.shelf, app.library).length}')),
                  ],
                  selected: {view},
                  onSelectionChanged: (v) => downloadsView.value = v.first,
                ),
              ));
            },
          );
          return view == 'saved'
              ? LibraryScreen(key: const ValueKey('saved'), saved: true, switcher: switcher)
              : _QueueScreen(key: const ValueKey('queue'), switcher: switcher);
        },
      );
}

class _QueueScreen extends StatefulWidget {
  final Widget switcher;
  const _QueueScreen({super.key, required this.switcher});
  @override
  State<_QueueScreen> createState() => _QueueScreenState();
}

class _QueueScreenState extends State<_QueueScreen> {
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
          final tools = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            widget.switcher,
            const SizedBox(height: 10),
            Align(
            alignment: Alignment.centerLeft,
            child: ChipRow([
              for (final f in filters.entries)
                ChoiceChip(
                  label: Text('${f.value.$1}  ${d.tasks.where(f.value.$2).length}'),
                  selected: show == f.key,
                  onSelected: (_) => setState(() => show = f.key),
                ),
            ]),
          ),
          ]);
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
            // Empty or not, the same list: the header (and its switch) never changes parent.
            body: ListView.separated(
                    padding: withBarRoom(context, EdgeInsets.only(top: header == null ? edge : 0, bottom: edge)),
                    itemCount: (l.isEmpty ? 1 : l.length) + off,
                    separatorBuilder: (_, i) => SizedBox(height: i < off ? 0 : 8),
                    itemBuilder: (_, at) {
                      if (at < off) return header!;
                      if (l.isEmpty) {
                        return const Padding(padding: EdgeInsets.only(top: 80), child: EmptyState(Icons.download_outlined, 'No downloads here'));
                      }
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

