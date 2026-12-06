import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/blacklist.dart';
import '../core/models.dart';
import '../core/query.dart';
import '../core/settings.dart';
import '../extensions/extension_source.dart';
import '../sources/source.dart';
import 'blacklist_screen.dart';
import 'desktop.dart';
import 'extension_look.dart';
import 'extensions_screen.dart';
import 'feed.dart';
import 'gallery_card.dart';
import 'lists.dart';
import 'search_screen.dart';
import 'settings_screen.dart';
import 'shelf_ui.dart';
import 'shell.dart';
import 'widgets.dart';

/// Installed sources, pinned first, then by name.
List<Source> sortedSources() {
  final pinned = app.settings.pinnedSources;
  final rest = [for (final s in app.sources.values) if (!pinned.contains(s.id)) s]
    ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  return [for (final id in pinned) ?app.sources[id], ...rest];
}

void togglePin(Source s) {
  final l = [...app.settings.pinnedSources];
  l.contains(s.id) ? l.remove(s.id) : l.add(s.id);
  app.settings.pinnedSources = l;
}

Widget sourceIcon(Source s, {double size = 36}) =>
    ExtensionIcon(s is ExtensionSource ? s.manifest : const {}, size: size);

void openSource(BuildContext context, Source s) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => SourceScreen(s.id)));

void openExtensionPage(BuildContext context, Source s) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ExtensionPage(s.id)));

void openFavorites(BuildContext context, Source s) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => FavoritesScreen(source: s.id)));

List<MenuAct> sourceActions(BuildContext context, Source s) => [
      MenuAct.header(s.name),
      MenuAct('Open', () => openSource(context, s), icon: Icons.open_in_new),
      MenuAct('Search ${s.name}', () => openSearch(context, s.id), icon: Icons.search),
      MenuAct(app.settings.pinnedSources.contains(s.id) ? 'Unpin' : 'Pin to the top', () => togglePin(s),
          icon: Icons.push_pin_outlined),
      if (s.hasFavorites) MenuAct('Favorites', () => openFavorites(context, s), icon: Icons.favorite_outline),
      MenuAct('Extension settings', () => openExtensionPage(context, s), icon: Icons.tune),
    ];

/// Browse while feeds have their own section: the search bar over the sources.
class BrowseSources extends StatelessWidget {
  const BrowseSources({super.key});

  @override
  Widget build(BuildContext context) => Pane(
        title: 'Browse',
        actions: [
          MenuButton(Icons.more_vert, 'More', () => [
                MenuAct('Extensions', () => nav.go('extensions'), icon: Icons.extension_outlined),
                MenuAct('Where feeds go…', () => openSettings('Feeds'), icon: Icons.dynamic_feed_outlined),
              ]),
        ],
        toolbar: app.settings.b('nav.search') ? const SearchLauncher() : null,
        body: const SourcesView(),
      );
}

/// Where Browse's bar searches: every source at once, or the only one.
String get _everySource => app.sources.length > 1 ? allSources : searchSource;

/// The search bar of Browse, or of one [source]'s page. Touch: a button that opens Search
/// ready to type, over saved and recent searches. Desktop: a field; Enter searches.
class SearchLauncher extends StatefulWidget {
  final String? source;
  const SearchLauncher({super.key, this.source});
  @override
  State<SearchLauncher> createState() => _SearchLauncherState();
}

class _SearchLauncherState extends State<SearchLauncher> {
  final text = TextEditingController();

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  String get target => widget.source ?? _everySource;

  void _open({String words = '', bool go = false}) => Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => SearchScreen(initial: FeedTab('', target, SearchQuery(text: words)), focus: !go, go: go)));

  Future<void> _build() async {
    final r = await editQuery(context, FeedTab('', target, SearchQuery(text: text.text.trim())));
    if (r != null && mounted) {
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => SearchScreen(initial: r, go: true)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette(context);
    final hint = target == allSources ? 'Search all sources' : 'Search ${app.sources[target]?.name ?? ''}';
    if (isDesktop(context)) {
      return Row(children: [
        Flexible(
          child: SearchBox(hint, controller: text, width: 460, onSubmitted: (v) {
            if (v.trim().isNotEmpty) _open(words: v.trim(), go: true);
          }),
        ),
        const SizedBox(width: 4),
        IconButton(tooltip: 'Search with filters', icon: const Icon(Icons.tune, size: 20), onPressed: _build),
      ]);
    }
    return Material(
      color: p.s.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(24),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: _open,
        child: SizedBox(
          height: 46,
          child: Row(children: [
            const SizedBox(width: 16),
            Icon(Icons.search, size: 21, color: p.muted),
            const SizedBox(width: 12),
            Expanded(child: Text(hint, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: p.muted, fontSize: 15))),
          ]),
        ),
      ),
    );
  }
}

/// The sources list: Browse's Sources tab.
class SourcesView extends StatefulWidget {
  const SourcesView({super.key});
  @override
  State<SourcesView> createState() => _SourcesViewState();
}

class _SourcesViewState extends State<SourcesView> {
  /// Language shown, or empty for all.
  String lang = '';

  /// From this many sources on, a language filter helps.
  static const _filterFrom = 8;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.settings, app.extensions, app.secrets]),
        builder: (context, _) {
          if (app.sources.isEmpty) return const NoSources();
          final all = sortedSources(), pinned = app.settings.pinnedSources;
          final langs = {for (final s in all) ...s.languages}.toList()..sort();
          final filter = all.length >= _filterFrom && langs.length > 1;
          if (!filter || !langs.contains(lang)) lang = '';
          final shown = [for (final s in all) if (lang.isEmpty || s.languages.contains(lang)) s];
          final top = [for (final s in shown) if (pinned.contains(s.id)) s];
          final rest = [for (final s in shown) if (!pinned.contains(s.id)) s];
          final edge = isDesktop(context) ? 24.0 : 16.0;
          return ListView(
            padding: withBarRoom(context, EdgeInsets.fromLTRB(edge, edge, edge, edge)),
            children: [
              if (filter)
                Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: ChipRow([
                    ChoiceChip(label: const Text('All languages'), selected: lang.isEmpty, onSelected: (_) => setState(() => lang = '')),
                    for (final l in langs)
                      ChoiceChip(label: Text(languageName(l)), selected: lang == l, onSelected: (_) => setState(() => lang = l)),
                  ]),
                ),
              if (top.isNotEmpty) Section(title: 'Pinned', children: [for (final s in top) _SourceRow(s)]),
              if (rest.isNotEmpty) Section(title: top.isEmpty ? null : 'Sources', children: [for (final s in rest) _SourceRow(s)]),
            ],
          );
        },
      );
}

class _SourceRow extends StatelessWidget {
  final Source source;
  const _SourceRow(this.source);

  @override
  Widget build(BuildContext context) {
    final s = source, pinned = app.settings.pinnedSources.contains(s.id);
    final langs = s.languages.map(languageName).join(', ');
    return Builder(
      builder: (row) => GestureDetector(
        onSecondaryTapUp: (d) => showActions(row, at: d.globalPosition, sourceActions(context, s)),
        onLongPress: isDesktop(context)
            ? null
            : () {
                haptic();
                showActions(row, sourceActions(context, s));
              },
        child: FieldRow(
          leading: sourceIcon(s),
          title: s.name,
          help: [if (langs.isNotEmpty) langs, if (s.signedIn) 'Signed in'].join(' · '),
          onTap: () => openSource(context, s),
          small: true,
          control: Row(mainAxisSize: MainAxisSize.min, children: [
            IconButton(
              tooltip: pinned ? 'Unpin' : 'Pin to the top',
              icon: Icon(pinned ? Icons.push_pin : Icons.push_pin_outlined, size: 20),
              onPressed: () => togglePin(s),
            ),
            const Icon(Icons.chevron_right),
          ]),
        ),
      ),
    );
  }
}

/// What Browse shows before any extension is installed.
class NoSources extends StatelessWidget {
  const NoSources({super.key});
  @override
  Widget build(BuildContext context) => EmptyState(
        Icons.extension_outlined,
        'No sources yet.\nExtensions add sites to browse, search and read: add a repo its author gives you, '
        'or install one from a file. Your library works without any.',
        action: Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: [
          FilledButton.tonal(onPressed: () => nav.go('extensions'), child: const Text('Add extensions')),
          OutlinedButton(onPressed: () => nav.go('library'), child: const Text('Open the library')),
        ]),
      );
}

/// Names for the language codes extensions use.
String languageName(String code) => const {
      'en': 'English', 'ja': 'Japanese', 'zh': 'Chinese', 'ko': 'Korean', 'es': 'Spanish', 'pt': 'Portuguese',
      'fr': 'French', 'de': 'German', 'it': 'Italian', 'ru': 'Russian', 'pl': 'Polish', 'tr': 'Turkish',
      'id': 'Indonesian', 'vi': 'Vietnamese', 'th': 'Thai', 'ar': 'Arabic', 'uk': 'Ukrainian', 'nl': 'Dutch',
    }[code.toLowerCase()] ??
    code;

/// One source: its own listing and feeds as tabs, search, and its account.
class SourceScreen extends StatefulWidget {
  final String id;
  const SourceScreen(this.id, {super.key});
  @override
  State<SourceScreen> createState() => _SourceScreenState();
}

class _SourceScreenState extends State<SourceScreen> {
  int at = 0;
  final visited = <int>{0};

  /// The listings this source offers: its plain one, then each feed.
  static List<FeedTab> tabsOf(Source s) => [
        FeedTab(s.sorts.values.firstOrNull ?? 'Latest', s.id, SearchQuery()),
        for (final MapEntry(:key, :value) in s.feeds.entries)
          if (key != 'search') FeedTab(value, s.id, SearchQuery(feed: key)),
      ];

  void _pick(int i) => setState(() {
        at = i;
        visited.add(i);
      });

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.extensions, app.secrets, app.settings]),
        builder: (context, _) {
          void back() => Navigator.of(context).maybePop();
          final s = app.sources[widget.id];
          if (s == null) return Pane(title: 'Source', onBack: back, body: const EmptyState(Icons.extension_off_outlined, 'Not installed'));
          final tabs = tabsOf(s);
          if (at >= tabs.length) at = 0;
          final t = tabs[at], desk = isDesktop(context);
          final pinned = app.settings.pinnedSources.contains(s.id);
          List<MenuAct> account() => [
                MenuAct.header(s.signedIn ? '${s.name} account' : 'Not signed in to ${s.name}'),
                if (s.hasFavorites) ...[
                  MenuAct('Favorites', () => openFavorites(context, s), icon: Icons.favorite_outline),
                  MenuAct('Import favorites into the library…', s.signedIn ? () => importFavoritesDialog(context, from: s) : null,
                      icon: Icons.bookmark_add_outlined),
                ],
                if (s.hasAccountBlacklist)
                  MenuAct('Import account blacklist into Filters', s.signedIn ? () => importAccountBlacklist(context, s) : null,
                      icon: Icons.filter_alt_outlined),
                const MenuAct.divider(),
                MenuAct(s.signedIn ? 'Account and settings' : 'Sign in and settings', () => openExtensionPage(context, s), icon: Icons.tune),
              ];
          final actions = <Widget>[
            if (s.hasFavorites)
              MenuButton(Icons.account_circle_outlined, 'Account', account)
            else
              BarAction(Icons.tune, 'Extension settings', () => openExtensionPage(context, s), iconOnly: true),
            MenuButton(Icons.more_vert, 'More', () => [
                  MenuAct('Refresh', () => refreshSignal.value++, icon: Icons.refresh),
                  MenuAct(feedsInBrowse ? 'Add "${t.name}" to Browse' : 'Add "${t.name}" to Feeds',
                      () => keepAsFeed(context, FeedTab('${s.name} ${t.name}', s.id, t.query)), icon: Icons.dynamic_feed_outlined),
                  MenuAct(pinned ? 'Unpin' : 'Pin to the top', () => togglePin(s), icon: Icons.push_pin_outlined),
                  ...layoutActions(),
                ]),
          ];
          Widget feed(int i) => TickerMode(
                enabled: i == at && TickerMode.valuesOf(context).enabled,
                child: visited.contains(i) ? feedFor(tabs[i], key: ValueKey('${s.id} ${tabs[i].query.toJson()}')) : const SizedBox(),
              );
          final many = tabs.length > 1;
          return Pane(
            title: s.name,
            subtitle: desk && many ? t.name : null,
            onBack: back,
            actions: actions,
            toolbar: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              SearchLauncher(source: s.id),
              if (desk && many)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Wrap(spacing: 6, runSpacing: 6, children: [
                      for (final (i, x) in tabs.indexed) ChoiceChip(label: Text(x.name), selected: i == at, onSelected: (_) => _pick(i)),
                    ]),
                  ),
                ),
            ]),
            body: !many
                ? feed(0)
                : desk
                    ? IndexedStack(index: at, children: [for (final i in tabs.indexed) feed(i.$1)])
                    : _TouchTabs(key: ValueKey(tabs.length), names: [for (final x in tabs) x.name], at: at, onPick: _pick, child: IndexedStack(index: at, children: [for (final i in tabs.indexed) feed(i.$1)])),
          );
        },
      );
}

/// A tab strip above [child] on touch screens.
class _TouchTabs extends StatefulWidget {
  final List<String> names;
  final int at;
  final ValueChanged<int> onPick;
  final Widget child;
  const _TouchTabs({super.key, required this.names, required this.at, required this.onPick, required this.child});
  @override
  State<_TouchTabs> createState() => _TouchTabsState();
}

class _TouchTabsState extends State<_TouchTabs> with SingleTickerProviderStateMixin {
  late final tab = TabController(length: widget.names.length, initialIndex: widget.at, vsync: this);

  @override
  void dispose() {
    tab.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(children: [
        Align(
          alignment: Alignment.centerLeft,
          child: TabBar(
            controller: tab,
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            onTap: (i) => i == widget.at ? topSignal.value++ : widget.onPick(i),
            tabs: [for (final n in widget.names) Tab(text: n, height: 42)],
          ),
        ),
        Expanded(child: widget.child),
      ]);
}

/// One query sent to every source: the first page of each, a row per source.
class AllSourcesResults extends StatefulWidget {
  /// Its words, tags and page limits go to each source; sorts, lists and options are each
  /// site's own, so they don't.
  final SearchQuery query;
  const AllSourcesResults(this.query, {super.key});
  @override
  State<AllSourcesResults> createState() => _AllSourcesResultsState();
}

class _AllSourcesResultsState extends State<AllSourcesResults> {
  /// Per source id: the first page, an error, or null while it loads.
  final results = <String, ({List<Gallery> items, Object? error})?>{};
  late final List<Source> sources = sortedSources();

  @override
  void initState() {
    super.initState();
    // Each source keeps its own request limits, so all of them go at once.
    sources.forEach(_run);
  }

  void _run(Source s) {
    results[s.id] = null;
    s.search(_forEach()).then((r) {
      if (mounted) setState(() => results[s.id] = (items: r.items, error: null));
    }, onError: (Object e) {
      if (mounted) setState(() => results[s.id] = (items: const <Gallery>[], error: e));
    });
  }

  SearchQuery _forEach() {
    final q = widget.query;
    return SearchQuery(text: q.text, include: [...q.include], exclude: [...q.exclude], minPages: q.minPages, maxPages: q.maxPages);
  }

  bool _hidden(Gallery g) {
    final s = app.settings;
    if (s.b('grid.hideSaved') && app.library.byKey.containsKey(g.key)) return true;
    return s.verdict(g, 'browse').action == BlAction.hide;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.settings, app.library]),
        builder: (context, _) {
          final edge = isDesktop(context) ? 24.0 : 16.0;
          // Narrow enough on a phone that the next cover peeks in: the row scrolls sideways.
          final w = math.min(app.settings.d('grid.width'), MediaQuery.sizeOf(context).width / 2.6).clamp(100.0, 180.0);
          final h = w / app.settings.d('grid.aspect') + captionHeight(context);
          final p = Palette(context), text = Theme.of(context).textTheme;
          return GridLayout(
            layout: 'cover',
            child: ListView(
              padding: withBarRoom(context, EdgeInsets.symmetric(vertical: edge)),
              children: [
                for (final s in sources)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 20),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      Padding(
                        padding: EdgeInsets.fromLTRB(edge, 0, edge - 8, 6),
                        child: Row(children: [
                          sourceIcon(s, size: 24),
                          const SizedBox(width: 10),
                          Expanded(child: Text(s.name, style: text.titleSmall?.copyWith(fontWeight: FontWeight.w600))),
                          TextButton(
                            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                                builder: (_) => SearchScreen(initial: FeedTab('', s.id, _forEach())))),
                            child: const Text('More'),
                          ),
                        ]),
                      ),
                      switch (results[s.id]) {
                        null => Padding(
                            padding: EdgeInsets.fromLTRB(edge, 8, edge, 8),
                            child: Row(children: [
                              const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                              const SizedBox(width: 12),
                              Expanded(child: WaitingText('Searching…', s)),
                            ])),
                        (error: final Object e, items: _) => Padding(
                            padding: EdgeInsets.symmetric(horizontal: edge),
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text('$e', maxLines: 3, style: TextStyle(color: p.s.error)),
                              if (checkSourceOf(e) case final id?)
                                Padding(
                                  padding: const EdgeInsets.only(top: 8),
                                  child: openCheckButton(id, () => setState(() => _run(s))),
                                ),
                            ])),
                        (items: final l, error: _) => switch ([for (final g in l) if (!_hidden(g)) g]) {
                            [] => Padding(
                                padding: EdgeInsets.symmetric(horizontal: edge),
                                child: Text(l.isEmpty ? 'Nothing found' : 'Only titles your filters hide', style: TextStyle(color: p.muted))),
                            final shown => SizedBox(
                                height: h,
                                child: ListView.separated(
                                  scrollDirection: Axis.horizontal,
                                  padding: EdgeInsets.symmetric(horizontal: edge),
                                  itemCount: shown.length,
                                  separatorBuilder: (_, _) => const SizedBox(width: 10),
                                  itemBuilder: (_, i) => SizedBox(width: w, child: GalleryCard(shown[i], key: ValueKey(shown[i].key))),
                                ),
                              ),
                          },
                      },
                    ]),
                  ),
              ],
            ),
          );
        },
      );
}
