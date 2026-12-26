import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/catalogue.dart' show catalogueSource;
import '../core/downloads.dart';
import '../core/query.dart';
import '../core/settings.dart';
import '../core/shelf.dart';
import '../core/l10n.dart';
import '../core/work.dart';
import '../sources/source.dart';
import 'browse.dart';
import 'catalogue_screen.dart';
import 'kit/kit.dart';
import 'feed.dart';
import 'gallery_card.dart';
import 'library_screen.dart';
import 'picked_title.dart';
import 'search_screen.dart';
import 'settings_screen.dart';
import 'shelf_ui.dart';
import 'shell.dart';
import 'tokens.dart';
import 'widgets.dart';
import 'navigation.dart';

/// Feeds as tabs in Browse, beside Sources, instead of a section of their own.
bool get feedsInBrowse => app.settings.s('browse.feeds') == 'tabs';

/// Whether Browse shows the catalogue.
bool get catalogueOn => app.settings.b('catalogue.on');

/// Browse has tabs: the catalogue's, or feeds beside Sources.
bool get browseTabbed => catalogueOn || feedsInBrowse;

/// The catalogue's tabs ([Navigation.catalogueTab]) when it's on, then the user's feeds (by index)
/// and [Navigation.sourcesTab] where `browse.sources` puts it. Only Sources after the catalogue
/// while feeds have their own section.
List<int> browseTabs() {
  final catalogue = [if (catalogueOn) for (var i = 0; i < app.settings.catalogueTabs.length; i++) Navigation.catalogueTab(i)];
  if (!feedsInBrowse) return [...catalogue, Navigation.sourcesTab];
  final n = app.settings.tabs.length, place = app.settings.s('browse.sources');
  return [
    ...catalogue,
    if (place == 'first') Navigation.sourcesTab,
    for (var i = 0; i < n; i++) i,
    if (place == 'last') Navigation.sourcesTab,
  ];
}

List<int> feedTabs() => [for (var i = 0; i < app.settings.tabs.length; i++) i];

int _shown(ValueNotifier<int> at, List<int> l) {
  if (l.contains(at.value)) return at.value;
  if (at.value == Navigation.openOn && app.settings.s('browse.openOn') == 'sources' && l.contains(Navigation.sourcesTab)) {
    return Navigation.sourcesTab;
  }
  return l.firstOrNull ?? 0;
}

/// [nav.homeTab] if it still exists, else the first.
int shownBrowseTab() => _shown(nav.homeTab, browseTabs());

int shownFeedTab() => _shown(nav.feedsTab, feedTabs());

Future<void> addFeed(BuildContext context, ValueNotifier<int> at) async {
  final r = await editQuery(context, FeedTab(tr('New feed'), searchSource, SearchQuery()), withName: true);
  if (r == null) return;
  app.settings.tabs = [...app.settings.tabs, r];
  at.value = app.settings.tabs.length - 1;
}

/// With a way to see it when Feeds isn't in the navigation.
void keepAsFeed(BuildContext context, FeedTab t) {
  final s = app.settings;
  s.tabs = [...s.tabs, t];
  final i = s.tabs.length - 1;
  void show() {
    if (feedsInBrowse) {
      nav.homeTab.value = i;
      nav.go('home');
    } else {
      if (!s.nav.contains('feeds')) s.nav = [...s.nav]..insert(s.nav.contains('home') ? s.nav.indexOf('home') + 1 : 0, 'feeds');
      nav.feedsTab.value = i;
      nav.go('feeds');
    }
  }

  toast(context, feedsInBrowse ? tr('Added to Browse') : tr('Added to Feeds'), action: (tr('Show'), show));
}

/// Browse: the installed sources, plus feeds as tabs if set that way.
class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.settings, app.extensions]),
        builder: (context, _) {
          if (app.sources.isEmpty && !catalogueOn) return Pane(title: tr('Browse'), body: NoSources());
          if (!browseTabbed) return const BrowseSources();
          return const _Tabbed(browse: true);
        },
      );
}

class FeedsScreen extends StatelessWidget {
  const FeedsScreen({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: app.extensions,
        builder: (context, _) => app.sources.isEmpty ? Pane(title: tr('Feeds'), body: NoSources()) : const _Tabbed(browse: false),
      );
}

/// Browse's tabs (with Sources) or the Feeds section's.
class _Tabbed extends StatefulWidget {
  final bool browse;
  const _Tabbed({required this.browse});
  @override
  State<_Tabbed> createState() => _TabbedState();
}

class _TabbedState extends State<_Tabbed> {
  final visited = <int>{};

  ValueNotifier<int> get at => widget.browse ? nav.homeTab : nav.feedsTab;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.settings, at, app.extensions]),
        builder: (context, _) {
          final tabs = app.settings.tabs, browse = widget.browse;
          final title = browse ? tr('Browse') : tr('Feeds');
          void edit() => openSettings('Feeds');
          final order = browse ? browseTabs() : feedTabs();
          if (order.isEmpty) {
            return Pane(
              title: title,
              actions: [BarAction(Icons.tune, tr('Customize feeds'), edit, iconOnly: true)],
              body: EmptyState(Icons.dynamic_feed_outlined,
                  tr('No feeds yet'),
                  action: FilledButton(onPressed: () => addFeed(context, at), child: Text(tr('Add a feed')))),
            );
          }
          final shown = browse ? shownBrowseTab() : shownFeedTab();
          final desk = isDesktop(context);
          if (!desk) return _TouchHome(tabs, order, at, browse: browse, key: ValueKey(order.join(' ')));
          visited.add(shown);
          final inSidebar = app.settings.b('side.feeds') && app.settings.s('side.mode') != 'icons' && MediaQuery.sizeOf(context).width >= 900;
          final chips = inSidebar
              ? null
              : Align(
                  alignment: Alignment.centerLeft,
                  child: Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: [
                    for (final i in order)
                      ChoiceChip(label: Text(browseTabName(i)), selected: i == shown, onSelected: (_) => at.value = i),
                    if (feedsInBrowse || !browse)
                      ActionChip(avatar: const Icon(Icons.edit_outlined, size: 16), label: Text(tr('Feeds')), onPressed: edit),
                  ]),
                );
          final body = IndexedStack(
            index: order.indexOf(shown),
            children: [
              for (final i in order)
                !visited.contains(i)
                    ? const SizedBox()
                    : i == Navigation.sourcesTab
                        ? const SourcesView()
                        : TickerMode(enabled: i == shown && TickerMode.valuesOf(context).enabled, child: PickList(view: i, child: browseTabBody(context, i, tabs))),
            ],
          );
          final c = Navigation.catalogueIndex(shown), field = browse && app.settings.b('nav.search');
          // As wide as its hint, and no wider than the other two buttons leave.
          double fieldWidth(double room) => math.min(room - 104, measureText(context, searchHint(c == null ? allSources : catalogueSource), Theme.of(context).textTheme.bodyMedium).width + 68);
          final feed = c == null && shown != Navigation.sourcesTab ? tabs[shown] : null;
          return BrowseBeside(
            view: shown,
            on: shown != Navigation.sourcesTab,
            builder: (context, beside, width) {
              final room = width * Pane.actionsShare, fieldWide = fieldWidth(room);
              return Pane(
              clear: beside,
              title: feed?.name ?? (c == null ? tr('Sources') : catalogueTabName(app.settings.catalogueTabs[c])),
              subtitle: feed == null ? null : describe(feed),
              actions: [
                if (field && feed == null) SizedBox(width: fieldWide, child: SearchLauncher(key: ValueKey(c == null), source: c == null ? null : catalogueSource, width: fieldWide)),
                if (c != null) ...[
                  const SizedBox(width: Gaps.min),
                  ...catalogueFilters(context, c, room - (field ? fieldWide + Gaps.min : 0) - 40),
                  MenuButton(moreIcon(context), tr('More'), () => [
                        ...catalogueTabActions(context, c),
                        const MenuAct.divider(),
                        MenuAct(tr('Refresh'), () => nav.refreshSignal.value++, icon: Icons.refresh),
                      ]),
                ],
                if (feed != null) ...[
                  BarAction(Icons.edit_outlined, tr('Edit feed'), () async {
                    final r = await editQuery(context, feed, withName: true);
                    if (r != null) app.settings.tabs = [...tabs]..[shown] = r;
                  }),
                  BarAction(Icons.refresh, tr('Refresh (F5)'), () => nav.refreshSignal.value++, iconOnly: true),
                  const GridTools(),
                ],
              ],
              toolbar: chips,
              body: body,
            );
            },
          );
        },
      );
}

/// A Browse or Feeds tab's name: a catalogue tab's, Sources, or a feed's.
String browseTabName(int i) {
  if (i == Navigation.sourcesTab) return tr('Sources');
  if (Navigation.catalogueIndex(i) case final c?) {
    final tabs = app.settings.catalogueTabs;
    return c < tabs.length ? catalogueTabName(tabs[c]) : '';
  }
  final tabs = app.settings.tabs;
  return i < tabs.length ? tabs[i].name : '';
}

/// What a catalogue or feed tab shows.
Widget browseTabBody(BuildContext context, int i, List<FeedTab> tabs) {
  if (Navigation.catalogueIndex(i) case final c?) {
    final q = app.settings.catalogueTabs[c].query;
    return CatalogueGrid(q, header: isDesktop(context) ? null : CatalogueFilterBar(c), key: ValueKey('catalogue $c ${q.toJson()}'));
  }
  return feedFor(tabs[i], key: ValueKey('${tabs[i].source}${tabs[i].query.toJson()}'));
}

int shownBrowseOrFeed(bool browse) => browse ? shownBrowseTab() : shownFeedTab();

/// [at] is the selection of the screen showing it.
List<MenuAct> feedActions(BuildContext context, int i, ValueNotifier<int> at) {
  final s = app.settings, tabs = s.tabs, t = tabs[i];
  void move(int d) {
    s.tabs = [...tabs]
      ..removeAt(i)
      ..insert(i + d, t);
    if (at.value == i) at.value = i + d;
  }

  return [
    MenuAct.header(t.name),
    MenuAct(tr('Edit'), () async {
      final r = await editQuery(context, t, withName: true);
      if (r != null) s.tabs = [...tabs]..[i] = r;
    }, icon: Icons.edit_outlined),
    MenuAct(tr('Open in Search'), () => searchFor(t), icon: Icons.search),
    MenuAct(tr('Duplicate'), () => s.tabs = [...tabs]..insert(i + 1, FeedTab.fromJson(t.toJson())..name = '${t.name} copy'), icon: Icons.copy),
    MenuAct(tr('Move left'), i == 0 ? null : () => move(-1), icon: Icons.arrow_back),
    MenuAct(tr('Move right'), i == tabs.length - 1 ? null : () => move(1), icon: Icons.arrow_forward),
    const MenuAct.divider(),
    MenuAct(tr('Remove'), () {
      s.tabs = [...tabs]..removeAt(i);
      toast(context, '“${t.name}” removed', undo: () => s.tabs = tabs);
    }, icon: Icons.delete_outline, danger: true),
  ];
}

class _TouchHome extends StatefulWidget {
  final List<FeedTab> tabs;

  final List<int> order;
  final ValueNotifier<int> at;
  final bool browse;
  const _TouchHome(this.tabs, this.order, this.at, {required this.browse, super.key});
  @override
  State<_TouchHome> createState() => _TouchHomeState();
}

class _TouchHomeState extends State<_TouchHome> with SingleTickerProviderStateMixin {
  ValueNotifier<int> get at => widget.at;
  late final tab = TabController(
      length: widget.order.length, initialIndex: widget.order.indexOf(widget.browse ? shownBrowseTab() : shownFeedTab()), vsync: this);

  @override
  void initState() {
    super.initState();
    tab.addListener(_moved);
    at.addListener(_asked);
  }

  @override
  void dispose() {
    at.removeListener(_asked);
    tab.dispose();
    super.dispose();
  }

  void _moved() {
    if (tab.indexIsChanging || at.value == widget.order[tab.index]) return;
    nav.bars.value = true;
    at.value = widget.order[tab.index];
  }

  void _asked() {
    final i = widget.order.indexOf(at.value);
    if (i >= 0 && i != tab.index && !tab.indexIsChanging) tab.index = i;
  }

  @override
  Widget build(BuildContext context) {
    final s = app.settings, tabs = widget.tabs, order = widget.order;
    Widget more() => MenuButton(moreIcon(context), tr('Options'), () => [
          MenuAct(tr('Refresh'), () => nav.refreshSignal.value++, icon: Icons.refresh),
          ...layoutActions(),
          const MenuAct.divider(),
          if (Navigation.catalogueIndex(at.value) case final c?) ...catalogueTabActions(context, c).skip(1) else ...[
            if (widget.browse && catalogueOn) MenuAct(tr('New catalogue tab…'), () => addCatalogueTab(context), icon: Icons.add),
            MenuAct(tr('Add a feed'), () => addFeed(context, at), icon: Icons.add),
            MenuAct(tr('Customize feeds'), () => openSettings('Feeds'), icon: Icons.tab),
          ],
        ]);
    final searchBar = widget.browse && s.b('nav.search');
    final bar = TabBar(
      controller: tab,
      isScrollable: true,
      tabAlignment: TabAlignment.start,
      onTap: (i) => tab.indexIsChanging ? at.value = order[i] : nav.topSignal.value++,
      tabs: [
        for (final i in order)
          if (i == Navigation.sourcesTab)
            Tab(text: tr('Sources'), height: 42)
          else
            Builder(builder: (c) => GestureDetector(
              behavior: HitTestBehavior.opaque,
              onLongPress: () {
                haptic();
                showActions(c, switch (Navigation.catalogueIndex(i)) {
                  final ci? => catalogueTabActions(context, ci),
                  null => feedActions(context, i, at),
                });
              },
              child: Tab(text: browseTabName(i), height: 42),
            )),
      ],
    );
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(children: [
          if (searchBar)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 2),
              child: const SearchLauncher(),
            ),
          Row(children: [Expanded(child: bar), more()]),
          Expanded(
            child: ListenableBuilder(
              listenable: at,
              builder: (context, _) => TabBarView(controller: tab, children: [
                for (final i in order)
                  i == Navigation.sourcesTab
                      ? const SourcesView()
                      : TickerMode(enabled: i == shownBrowseOrFeed(widget.browse) && TickerMode.valuesOf(context).enabled, child: browseTabBody(context, i, tabs)),
              ]),
            ),
          ),
        ]),
      ),
    );
  }
}

class FavoritesScreen extends StatefulWidget {
  /// Opened from a source's page; null for the Favorites section, every source.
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
  var _sync = Stop();
  List<FavoriteFolder> folders = const [];
  String? _foldersOf;

  @override
  void initState() {
    super.initState();
    nav.refreshSignal.addListener(_reloadFolders);
  }

  @override
  void dispose() {
    nav.refreshSignal.removeListener(_reloadFolders);
    _sync.stop();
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
    final stop = _sync = Stop();
    setState(() => progress = tr('Reading favorites…'));
    try {
      final (seen, queued) = await app.downloads.syncFavorites(s,
          query: query,
          folder: folder,
          stop: stop,
          onQueued: app.keepDownload,
          onProgress: (a, b) => mounted ? setState(() => progress = b == null ? tr('{n} found…', {'n': a}) : tr('{n} found, {queued} queued…', {'n': a, 'queued': b})) : null);
      if (mounted) {
        toast(context, stop.stopped && queued == 0 ? tr('Stopped after {n} favorites, nothing queued', {'n': seen}) : tr('{n} favorites, {queued} new downloads queued', {'n': seen, 'queued': queued}));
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
                title: tr('Favorites'),
                onBack: back,
                body: EmptyState(Icons.favorite_border, tr('No source with favorites'),
                    action: FilledButton.tonal(onPressed: () => openSettings('Extensions'), child: Text(tr('Add extensions')))));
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
                MenuAct(tr('All folders'), () => setState(() => folder = ''), checked: folder.isEmpty),
                for (final f in folders)
                  MenuAct(f.name, () => setState(() => folder = f.id), checked: f.id == folder, hint: f.count > 0 ? '${f.count}' : ''),
              ];
          final tools = Wrap(spacing: Gaps.wide, runSpacing: Gaps.min, crossAxisAlignment: WrapCrossAlignment.center, children: [
            if (!one) SizedBox(
              width: isDesktop(context) ? null : double.infinity,
              child: AppSegments(
                segments: [for (final x in all) (x.id, x.name)],
                selected: source,
                onChanged: pick,
              ),
            ),
            if (s.signedIn) SearchBox(tr('Search favorites'), focus: _search, onSubmitted: (v) => setState(() => query = v.trim())),
            if (s.signedIn && folders.isNotEmpty)
              MenuButton(Icons.folder_outlined, tr('Folder'), label: folderName ?? tr('All folders'), pill: true, folderItems),
          ]);
          final header = isDesktop(context) ? null : PaneHeader(key: _header, child: tools);
          return Pane(
            title: tr('Favorites'),
            subtitle: switch ([if (one) s.name, if (!s.signedIn) tr('Not connected')].join(' · ')) { '' => null, final x => x },
            onBack: back,
            actions: [
              if (s.signedIn) ...[
                // Touch bars have no room; there it's in the library's tab menu and Settings › Library.
                if (isDesktop(context))
                  BarAction(Icons.bookmark_add_outlined, tr('Add to library…'), () => importFavoritesDialog(context, from: s, folder: folder), iconOnly: true),
                BarAction(Icons.refresh, tr('Refresh (F5)'), () => nav.refreshSignal.value++, iconOnly: true),
                const GridTools(),
              ],
            ],
            fab: s.signedIn && progress == null
                ? PaneButton(Icons.download, query.isEmpty && folder.isEmpty ? tr('Download all') : tr('Download these'), _downloadAll)
                : null,
            toolbar: tools,
            header: header == null ? null : _header,
            compact: [
              if (s.signedIn) BarAction(Icons.search, tr('Search favorites'), () => revealHeader(_header, _search), iconOnly: true),
              if (s.signedIn && folders.isNotEmpty) MenuButton(Icons.folder_outlined, folderName ?? tr('All folders'), folderItems),
              if (all.length > 1)
                MenuButton(Icons.swap_horiz, s.name, () => [for (final x in all) MenuAct(x.name, () => pick(x.id), checked: x.id == source)]),
            ],
            body: Column(children: [
              if (progress != null)
                Material(
                  color: Palette(context).s.secondaryContainer,
                  child: ListTile(
                    leading: const Spinner(size: 20),
                    title: WaitingText(progress!, s),
                    trailing: TextButton(onPressed: () => _sync.stop(), child: Text(tr('Stop'))),
                  ),
                ),
              Expanded(
                child: s.signedIn
                    ? Feed((c, stop) => s.favorites(cursor: c, query: query, folder: folder, stop: stop),
                        key: ValueKey('$source $folder $query'), where: 'favorites', header: header)
                    : Column(children: [
                        ?header,
                        Expanded(child: EmptyState(Icons.favorite_border, tr('Sign in to {site}', {'site': s.name}))),
                      ]),
              ),
            ]),
          );
        },
      );
}

/// After asking. Saved galleries stay.
Future<void> cancelAllDownloads(BuildContext? c) async {
  c ??= nav.keys[nav.current]?.currentContext;
  final n = app.downloads.tasks.where((t) => t.status != DlStatus.done).length;
  if (c == null || n == 0) return;
  final ok = await confirm(c, plural(n, 'Cancel 1 download?', 'Cancel {n} downloads?'),
      tr('Finished ones stay.'),
      ok: tr('Cancel all'), cancel: tr('Keep them'), danger: true);
  if (ok) app.downloads.cancelUnfinished();
}

/// The queue, and everything saved on disk (in the library or not).
class DownloadsScreen extends StatefulWidget {
  const DownloadsScreen({super.key});
  @override
  State<DownloadsScreen> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends State<DownloadsScreen> {
  @override
  void initState() {
    super.initState();
    // Decided once, so the view doesn't jump to Saved when the queue empties under the user.
    nav.downloadsView.value ??= app.downloads.tasks.any((t) => t.status != DlStatus.done) ? 'queue' : 'saved';
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: nav.downloadsView,
        builder: (context, _) {
          final view = nav.downloadsView.value ?? 'queue';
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
                child: AppSegments(
                  segments: [
                    ('queue', queued == 0 ? tr('Queue') : '${tr('Queue')}  $queued'),
                    ('saved', '${tr('Saved', const {}, 'downloads')}  ${savedTitles(app.shelf, app.library).length}'),
                  ],
                  selected: view,
                  onChanged: (v) => nav.downloadsView.value = v,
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
            'all': (tr('All'), (_) => true),
            'open': (tr('In progress'), open),
            'failed': (tr('Failed'), (t) => t.status == DlStatus.failed),
            'done': (tr('Finished'), (t) => t.status == DlStatus.done),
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
            title: tr('Downloads'),
            subtitle: d.paused ? tr('Paused') : null,
            actions: [
              BarAction(d.paused ? Icons.play_arrow : Icons.pause, d.paused ? tr('Resume all') : tr('Pause all'), () => d.setPaused(!d.paused)),
              if (isDesktop(context)) ...[
                BarAction(Icons.replay, tr('Retry failed'), failed ? d.retryFailed : null),
                BarAction(Icons.cleaning_services_outlined, tr('Clear finished'), finished ? d.clearDone : null),
                BarAction(Icons.cancel_outlined, tr('Cancel all'), unfinished ? () => cancelAllDownloads(context) : null),
              ] else
                // A phone's bar has no room for these beside the title.
                MenuButton(Icons.more_horiz, tr('More'), () => [
                      MenuAct(tr('Retry failed'), failed ? d.retryFailed : null, icon: Icons.replay),
                      MenuAct(tr('Clear finished'), finished ? d.clearDone : null, icon: Icons.cleaning_services_outlined),
                      MenuAct(tr('Cancel all…'), unfinished ? () => cancelAllDownloads(context) : null, icon: Icons.cancel_outlined, danger: true),
                    ]),
            ],
            toolbar: tools,
            header: header == null ? null : _header,
            compact: [
              MenuButton(Icons.filter_list, tr('Show: {what}', {'what': filters[show]!.$1}), () => [
                    for (final f in filters.entries) MenuAct(f.value.$1, () => setState(() => show = f.key), checked: show == f.key),
                  ]),
            ],
            // Same list empty or not, so the header (and its switch) keeps its parent.
            body: ListView.separated(
                    padding: withBarRoom(context, EdgeInsets.only(top: header == null ? edge : 0, bottom: edge)),
                    itemCount: (l.isEmpty ? 1 : l.length) + off,
                    separatorBuilder: (_, i) => SizedBox(height: i < off ? 0 : 8),
                    itemBuilder: (_, at) {
                      if (at < off) return header!;
                      if (l.isEmpty) {
                        return Padding(padding: EdgeInsets.only(top: 80), child: EmptyState(Icons.download_outlined, tr('No downloads here')));
                      }
                      final t = l[at - off];
                      // Pages done tell only their task: its row is built again, not the list.
                      return ListenableBuilder(listenable: d.part(t.gallery.key), builder: (_, _) {
                        final total = t.gallery.pages;
                        final (icon, color, label) = switch (t.status) {
                          DlStatus.running => (Icons.downloading, p.s.primary, tr('{done} of {n} pages', {'done': t.done, 'n': total})),
                          DlStatus.queued => (Icons.schedule, p.muted, switch (d.waitsUntil(t)) {
                              final u? => tr('The site asks to wait until {time}', {'time': TimeOfDay.fromDateTime(u).format(context)}),
                              null => tr('Waiting'),
                            }),
                          DlStatus.paused => (Icons.pause_circle_outline, p.muted, tr('Paused')),
                          DlStatus.failed => (Icons.error_outline, p.s.error, t.error.isEmpty ? tr('Failed') : t.error),
                          DlStatus.done => (Icons.check_circle_outline, p.s.primary, plural(total, '1 page saved', '{n} pages saved')),
                        };
                        return Padding(padding: EdgeInsets.symmetric(horizontal: edge), child: Builder(builder: (row) => Material(
                          color: p.card,
                          clipBehavior: Clip.antiAlias,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Radii.md), side: p.side),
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
                                    TitleText(displayTitle(t.gallery), maxLines: isDesktop(context) ? 1 : 2,
                                        style: text.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
                                    const SizedBox(height: 3),
                                    Text('${app.sources[t.gallery.source]?.name ?? ''}  ·  $label', maxLines: 2, overflow: TextOverflow.ellipsis,
                                        style: text.bodySmall?.copyWith(color: t.status == DlStatus.failed ? p.s.error : p.muted)),
                                    if (t.status == DlStatus.running)
                                      WaitLine(app.sources[t.gallery.source], textAlign: TextAlign.start, style: text.bodySmall?.copyWith(color: p.muted)),
                                    if (t.status == DlStatus.running)
                                      Padding(
                                          padding: const EdgeInsets.only(top: 7, right: 8),
                                          child: ProgressBar(value: total > 0 ? t.done / total : null, height: 5, radius: BorderRadius.circular(Radii.xs))),
                                  ]),
                                ),
                                const SizedBox(width: 8),
                                if (t.status == DlStatus.running || t.status == DlStatus.queued)
                                  IconButton(tooltip: tr('Pause'), icon: const Icon(Icons.pause, size: 20), onPressed: () => d.pause(t)),
                                if (t.status == DlStatus.paused || t.status == DlStatus.failed)
                                  IconButton(tooltip: tr('Resume'), icon: const Icon(Icons.play_arrow, size: 20), onPressed: () => d.resume(t)),
                                if (t.status == DlStatus.done && app.library.byKey.containsKey(t.gallery.key))
                                  IconButton(
                                      tooltip: tr('Read'),
                                      icon: const Icon(Icons.menu_book, size: 20),
                                      onPressed: () => openReader(context, t.gallery, item: app.library.byKey[t.gallery.key])),
                                IconButton(tooltip: tr('Remove from list'), icon: const Icon(Icons.close, size: 20), onPressed: () => d.remove(t)),
                              ]),
                            ),
                          ),
                        )));
                      });
                    },
                  ),
          );
        },
      );
}

