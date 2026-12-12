import 'dart:collection';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/blacklist.dart';
import '../core/models.dart';
import '../core/query.dart';
import '../core/settings.dart';
import '../core/l10n.dart';
import '../extensions/extension_source.dart';
import '../extensions/protocol.dart' show siteOf;
import '../sources/source.dart';
import 'best_versions.dart';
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
import 'tokens.dart';
import 'widgets.dart';
import '../core/telemetry.dart';

/// Pinned first, then by name.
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
      MenuAct(tr('Open'), () => openSource(context, s), icon: Icons.open_in_new),
      MenuAct(tr('Search {site}', {'site': s.name}), () => openSearch(context, s.id), icon: Icons.search),
      MenuAct(app.settings.pinnedSources.contains(s.id) ? tr('Unpin') : tr('Pin to the top'), () => togglePin(s),
          icon: Icons.push_pin_outlined),
      if (s.hasFavorites) MenuAct(tr('Favorites'), () => openFavorites(context, s), icon: Icons.favorite_outline),
      MenuAct(tr('Extension settings'), () => openExtensionPage(context, s), icon: Icons.tune),
    ];

/// Browse while feeds have their own section.
class BrowseSources extends StatelessWidget {
  const BrowseSources({super.key});

  @override
  Widget build(BuildContext context) => Pane(
        title: tr('Browse'),
        actions: [
          MenuButton(moreIcon(context), tr('More'), () => [
                MenuAct(tr('Extensions'), () => nav.go('extensions'), icon: Icons.extension_outlined),
                MenuAct(tr('Where feeds go…'), () => openSettings('Feeds'), icon: Icons.dynamic_feed_outlined),
              ]),
        ],
        toolbar: app.settings.b('nav.search') ? const SearchLauncher() : null,
        body: const SourcesView(),
      );
}

/// Every source at once, or the only one.
String get _everySource => app.sources.length > 1 ? allSources : searchSource;

/// Browse's search bar, or a source page's. Touch: a button that opens Search ready to type over
/// saved and recent searches. Desktop: a field; Enter searches.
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
    if (widget.source == null) browseTyped.value = '';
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
    final hint = target == allSources ? tr('Search all sources') : tr('Search {site}', {'site': app.sources[target]?.name ?? ''});
    if (isDesktop(context)) {
      return Row(children: [
        Flexible(
          child: SearchBox(hint, controller: text, width: 460, onChanged: widget.source == null ? (v) => browseTyped.value = v : null, onSubmitted: (v) {
            if (v.trim().isNotEmpty) _open(words: v.trim(), go: true);
          }),
        ),
        const SizedBox(width: 4),
        IconButton(tooltip: tr('Search with filters'), icon: const Icon(Icons.tune, size: 20), onPressed: _build),
      ]);
    }
    return Material(
      color: p.s.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(Radii.xl),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: _open,
        child: SizedBox(
          height: 48,
          child: Row(children: [
            const SizedBox(width: 16),
            Icon(Icons.search, size: 21, color: p.muted),
            const SizedBox(width: 12),
            Expanded(child: Text(hint, maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: p.muted))),
          ]),
        ),
      ),
    );
  }
}

class SourcesView extends StatefulWidget {
  const SourcesView({super.key});
  @override
  State<SourcesView> createState() => _SourcesViewState();
}

Map<String, String> get _sortChoices => options.firstWhere((o) => o.key == 'browse.sort').choiceLabels;

/// What the desktop search field holds, so the list can narrow to matching sources.
final browseTyped = ValueNotifier('');

String _code(String l) => l.toLowerCase();

class _SourcesViewState extends State<SourcesView> {
  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.settings, app.extensions, app.secrets, browseTyped]),
        builder: (context, _) {
          if (app.sources.isEmpty) return const NoSources();
          final set = app.settings, pinned = set.pinnedSources, use = set.sourceUse;
          final spelled = {for (final s in app.sources.values) for (final l in s.languages) _code(l): l};
          final langs = spelled.keys.toList()..sort((a, b) => languageName(spelled[a]!).compareTo(languageName(spelled[b]!)));
          final mine = {for (final l in set.browseLanguages) if (langs.contains(l)) l};
          final typed = browseTyped.value.trim().toLowerCase();
          bool wanted(Source s) =>
              (mine.isEmpty || s.languages.isEmpty || s.languages.any((l) => mine.contains(_code(l)))) &&
              (typed.isEmpty || s.name.toLowerCase().contains(typed));

          final byName = [for (final s in app.sources.values) if (wanted(s)) s]
            ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
          DateTime last(Source s) => use[s.id]?.last ?? DateTime(0);
          final sorted = switch (set.s('browse.sort')) {
            'recent' => [...byName]..sort((a, b) => last(b).compareTo(last(a))),
            'most' => [...byName]..sort((a, b) => (use[b.id]?.count ?? 0).compareTo(use[a.id]?.count ?? 0)),
            _ => byName,
          };
          final top = [for (final id in pinned) ?sorted.where((s) => s.id == id).firstOrNull];
          final recent = set.d('browse.recent') < 1 || set.s('browse.sort') == 'recent'
              ? <Source>[]
              : ([for (final s in byName) if (!pinned.contains(s.id) && use.containsKey(s.id)) s]..sort((a, b) => last(b).compareTo(last(a))))
                  .take(set.d('browse.recent').round())
                  .toList();
          final rest = [for (final s in sorted) if (!pinned.contains(s.id) && !recent.contains(s)) s];
          final edge = isDesktop(context) ? 24.0 : 16.0;
          return ListView(
            padding: withBarRoom(context, EdgeInsets.fromLTRB(edge, edge / 2, edge, edge)),
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: [
                  if (langs.length > 1)
                    TextButton.icon(
                      icon: const Icon(Icons.translate, size: 18),
                      label: Text(mine.isEmpty
                          ? tr('All languages')
                          : mine.length == 1
                              ? languageName(spelled[mine.single]!)
                              : '${languageName(spelled[mine.first]!)} +${mine.length - 1}'),
                      onPressed: () => _pickLanguages(context, langs, mine, spelled),
                    ),
                  Builder(
                    builder: (b) => TextButton.icon(
                      icon: const Icon(Icons.sort, size: 18),
                      label: Text(_sortChoices[set.s('browse.sort')] ?? tr('Name')),
                      onPressed: () => showActions(b, [
                        MenuAct.header(tr('Sort sources by')),
                        for (final MapEntry(:key, :value) in _sortChoices.entries)
                          MenuAct(value, () => set.set('browse.sort', key), checked: set.s('browse.sort') == key),
                      ]),
                    ),
                  ),
                ]),
              ),
              if (top.isNotEmpty) Section(title: tr('Pinned'), children: [for (final s in top) _SourceRow(s, mine)]),
              if (recent.isNotEmpty) Section(title: tr('Recent'), children: [for (final s in recent) _SourceRow(s, mine)]),
              if (rest.isNotEmpty)
                Section(title: top.isEmpty && recent.isEmpty ? null : tr('All sources'), children: [for (final s in rest) _SourceRow(s, mine)]),
              if (top.isEmpty && recent.isEmpty && rest.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(typed.isNotEmpty ? tr('No source is called “{name}”. Press Enter to search all sources for it.', {'name': browseTyped.value.trim()}) : tr('No source in these languages.'),
                      textAlign: TextAlign.center, style: TextStyle(color: Palette(context).muted)),
                ),
            ],
          );
        },
      );

  Future<void> _pickLanguages(BuildContext context, List<String> langs, Set<String> mine, Map<String, String> spelled) async {
    final picked = {...mine};
    Widget list(BuildContext c, StateSetter set) => Column(mainAxisSize: MainAxisSize.min, children: [
          for (final l in langs)
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: picked.contains(l),
              title: Text(languageName(spelled[l]!)),
              onChanged: (on) => set(() => on == true ? picked.add(l) : picked.remove(l)),
            ),
        ]);
    final help = tr('None ticked: all');
    final r = await showDialog<List<String>>(
      context: context,
      animationStyle: Motion.popup,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => iosStyle(c)
            ? IosAlert(
                title: tr('Languages'),
                ok: tr('Done'),
                content: ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * .55),
                    child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [Text(help), list(c, set)]))),
                onOk: () => Navigator.pop(c, picked.toList()))
            : AlertDialog(
                title: Text(tr('Languages')),
                content: SizedBox(
                    width: 360,
                    child: SingleChildScrollView(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                      Text(help),
                      const SizedBox(height: 8),
                      list(c, set),
                    ]))),
                actions: [
                  TextButton(onPressed: () => set(picked.clear), child: Text(tr('Clear'))),
                  TextButton(onPressed: () => Navigator.pop(c), child: Text(tr('Cancel'))),
                  FilledButton(onPressed: () => Navigator.pop(c, picked.toList()), child: Text(tr('Done'))),
                ],
              ),
      ),
    );
    if (r != null) app.settings.browseLanguages = [for (final l in langs) if (r.contains(l)) l];
  }
}

/// One line: the languages (the user's first), else the site.
String sourceSummary(Source s, Set<String> mine) {
  bool picked(String l) => mine.contains(_code(l));
  final langs = [...s.languages]..sort((a, b) => (picked(a) ? 0 : 1).compareTo(picked(b) ? 0 : 1));
  return switch (langs.length) {
    0 => s is ExtensionSource ? (siteOf(s.manifest)?.host.replaceFirst(RegExp(r'^www\.'), '') ?? '') : '',
    1 => languageName(langs.single),
    _ => '${languageName(langs.first)} +${langs.length - 1}',
  };
}

class _SourceRow extends StatelessWidget {
  final Source source;
  final Set<String> mine;
  const _SourceRow(this.source, this.mine);

  @override
  Widget build(BuildContext context) {
    final s = source;
    return Builder(
      builder: (row) => FieldRow(
          onSecondaryTapUp: (d) => showActions(row, at: d.globalPosition, sourceActions(context, s)),
          onLongPress: isDesktop(context)
              ? null
              : () {
                  haptic();
                  showActions(row, sourceActions(context, s));
                },
          leading: sourceIcon(s, size: 32),
          leadingWidth: 32,
          title: s.name,
          help: sourceSummary(s, mine),
          helpLines: 1,
          onTap: () => openSource(context, s),
          small: true,
          control: Row(mainAxisSize: MainAxisSize.min, children: [
            if (s.signedIn)
              Tooltip(
                message: tr('Signed in'),
                child: Semantics(label: tr('Signed in'), child: Icon(Icons.how_to_reg_outlined, size: 18, color: Palette(context).muted)),
              ),
            const Icon(Icons.chevron_right),
          ])),
    );
  }
}

class NoSources extends StatelessWidget {
  const NoSources({super.key});
  @override
  Widget build(BuildContext context) => EmptyState(
        Icons.extension_outlined,
        tr('No sources yet'),
        action: Wrap(spacing: Gaps.min, runSpacing: Gaps.min, alignment: WrapAlignment.center, children: [
          FilledButton.tonal(onPressed: () => nav.go('extensions'), child: Text(tr('Add extensions'))),
          OutlinedButton(onPressed: () => nav.go('library'), child: Text(tr('Open the library'))),
        ]),
      );
}

/// For the language codes extensions use, with a region when they give one (`pt-BR`).
String languageName(String code) {
  final names = {
    'en': tr('English'), 'ja': tr('Japanese'), 'zh': tr('Chinese'), 'ko': tr('Korean'), 'es': tr('Spanish'), 'pt': tr('Portuguese'),
    'fr': tr('French'), 'de': tr('German'), 'it': tr('Italian'), 'ru': tr('Russian'), 'pl': tr('Polish'), 'tr': tr('Turkish'),
    'id': tr('Indonesian'), 'vi': tr('Vietnamese'), 'th': tr('Thai'), 'ar': tr('Arabic'), 'uk': tr('Ukrainian'), 'nl': tr('Dutch'),
    'hi': tr('Hindi'), 'ms': tr('Malay'), 'fil': tr('Filipino'), 'tl': tr('Tagalog'), 'he': tr('Hebrew'), 'fa': tr('Persian'),
  };
  final regions = {'br': tr('Brazil'), 'pt': tr('Portugal'), '419': tr('Latin America'), 'mx': tr('Mexico'), 'hk': tr('Hong Kong'), 'tw': tr('Taiwan'), 'cn': tr('China'), 'hant': tr('Traditional'), 'hans': tr('Simplified')};
  final parts = code.toLowerCase().split(RegExp('[-_]'));
  final name = names[parts.first];
  if (name == null) return code;
  if (parts.length == 1) return name;
  final region = regions[parts[1]];
  return region == null ? '$name (${parts[1].toUpperCase()})' : '$name ($region)';
}


/// Its own listing and feeds as tabs, search, and its account.
class SourceScreen extends StatefulWidget {
  final String id;
  const SourceScreen(this.id, {super.key});
  @override
  State<SourceScreen> createState() => _SourceScreenState();
}

class _SourceScreenState extends State<SourceScreen> {
  int at = 0;
  final visited = <int>{0};

  @override
  void initState() {
    super.initState();
    // For Browse's Recent and sort; kept only with history on.
    if (app.settings.b('priv.history')) Future.microtask(() => app.settings.openedSource(widget.id));
  }

  /// The plain listing, then each feed.
  static List<FeedTab> tabsOf(Source s) => [
        FeedTab(s.sorts.values.firstOrNull ?? tr('Latest'), s.id, SearchQuery()),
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
          if (s == null) return Pane(title: tr('Source'), onBack: back, body: EmptyState(Icons.extension_off_outlined, tr('Not installed')));
          final tabs = tabsOf(s);
          if (at >= tabs.length) at = 0;
          final t = tabs[at], desk = isDesktop(context);
          final pinned = app.settings.pinnedSources.contains(s.id);
          List<MenuAct> account() => [
                MenuAct.header(s.signedIn ? tr('{site} account', {'site': s.name}) : tr('Not signed in to {site}', {'site': s.name})),
                if (s.hasFavorites) ...[
                  MenuAct(tr('Favorites'), () => openFavorites(context, s), icon: Icons.favorite_outline),
                  MenuAct(tr('Import favorites into the library…'), s.signedIn ? () => importFavoritesDialog(context, from: s) : null,
                      icon: Icons.bookmark_add_outlined),
                ],
                if (s.hasAccountBlacklist)
                  MenuAct(tr('Import account blacklist into Filters'), s.signedIn ? () => importAccountBlacklist(context, s) : null,
                      icon: Icons.filter_alt_outlined),
                const MenuAct.divider(),
                MenuAct(s.signedIn ? tr('Account and settings') : tr('Sign in and settings'), () => openExtensionPage(context, s), icon: Icons.tune),
              ];
          final actions = <Widget>[
            if (s.hasFavorites)
              MenuButton(Icons.account_circle_outlined, tr('Account'), account)
            else
              BarAction(Icons.tune, tr('Extension settings'), () => openExtensionPage(context, s), iconOnly: true),
            MenuButton(moreIcon(context), tr('More'), () => [
                  MenuAct(tr('Refresh'), () => refreshSignal.value++, icon: Icons.refresh),
                  MenuAct(feedsInBrowse ? tr('Add “{name}” to Browse', {'name': t.name}) : tr('Add “{name}” to Feeds', {'name': t.name}),
                      () => keepAsFeed(context, FeedTab('${s.name} ${t.name}', s.id, t.query)), icon: Icons.dynamic_feed_outlined),
                  MenuAct(pinned ? tr('Unpin') : tr('Pin to the top'), () => togglePin(s), icon: Icons.push_pin_outlined),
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
                    child: Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: [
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

/// The first page of each source, one row per source.
class AllSourcesResults extends StatefulWidget {
  /// Words, tags and page limits go to each source; sorts, lists and options are per site so
  /// they don't.
  final SearchQuery query;
  const AllSourcesResults(this.query, {super.key});
  @override
  State<AllSourcesResults> createState() => _AllSourcesResultsState();
}

class _AllSourcesResultsState extends State<AllSourcesResults> with RebuildWhenShown {
  /// First page, an error, or null while loading.
  final results = <String, ({List<Gallery> items, Object? error})?>{};
  late final List<Source> sources = sortedSources();

  /// Each source's results minus those the user's filters hide, until the filters or the
  /// library change: checking every result of every source on each answer cost 20–70 ms a frame.
  final _shown = <String, List<Gallery>>{};

  @override
  void initState() {
    super.initState();
    // Each source has its own rate limits, so all go at once.
    Telemetry.log('allSearch', {'sources': sources.length});
    // A few at a time: a hundred sources starting together stalled the app for a third of a
    // second and ran 800 threads.
    _queue.addAll(sources);
    for (var i = app.settings.d('search.parallel').round(); i > 0 && _queue.isNotEmpty; i--) {
      _run(_queue.removeFirst());
    }
    app.settings.addListener(_refilter);
    app.library.addListener(_refilter);
  }

  @override
  void dispose() {
    app.settings.removeListener(_refilter);
    app.library.removeListener(_refilter);
    super.dispose();
  }

  void _refilter() => whenShown(_shown.clear);

  List<Gallery> _shownOf(String id, List<Gallery> items) =>
      _shown[id] ??= Telemetry.time('filter', () => [for (final g in items) if (!_hidden(g)) g], () => {'src': id, 'n': items.length});

  void _run(Source s) {
    results[s.id] = null;
    _shown.remove(s.id);
    s.search(_forEach()).then((r) {
      if (mounted) whenShown(() => results[s.id] = (items: r.items, error: null));
    }, onError: (Object e) {
      if (mounted) whenShown(() => results[s.id] = (items: const <Gallery>[], error: e));
    }).whenComplete(() {
      if (mounted && _queue.isNotEmpty) _run(_queue.removeFirst());
    });
  }

  final _queue = Queue<Source>();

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
  Widget build(BuildContext context) {
    final edge = isDesktop(context) ? 24.0 : 16.0;
    // Narrow enough on a phone that the next cover peeks in.
    final w = math.min(app.settings.d('grid.width'), MediaQuery.sizeOf(context).width / 2.6).clamp(100.0, 180.0);
    final h = w / app.settings.d('grid.aspect') + captionHeight(context);
    final p = Palette(context), text = Theme.of(context).textTheme;
    final versions = app.settings.b('versions.show') && sources.length > 1;
    // Sections one by one, built as they scroll in: a phone can have a hundred sources.
    return GridLayout(
      layout: 'cover',
      child: ListView.builder(
        padding: withBarRoom(context, EdgeInsets.symmetric(vertical: edge)),
        itemCount: sources.length + (versions ? 1 : 0),
        itemBuilder: (context, i) {
          if (versions && i == 0) {
            return Padding(
              padding: EdgeInsets.symmetric(horizontal: edge),
              child: BestVersions({
                for (final s in sources)
                  if (results[s.id] case (items: final l, error: null)) s.id: _shownOf(s.id, l),
              }),
            );
          }
          final s = sources[i - (versions ? 1 : 0)];
          return Padding(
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
                    child: Text(tr('More')),
                  ),
                ]),
              ),
              switch (results[s.id]) {
                null => Padding(
                    padding: EdgeInsets.fromLTRB(edge, 8, edge, 8),
                    child: Row(children: [
                      const Spinner(size: 16),
                      const SizedBox(width: 12),
                      Expanded(child: WaitingText(tr('Searching…'), s)),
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
                (items: final l, error: _) => switch (_shownOf(s.id, l)) {
                    [] => Padding(
                        padding: EdgeInsets.symmetric(horizontal: edge),
                        child: Text(l.isEmpty ? tr('Nothing found') : tr('Only titles your filters hide'), style: TextStyle(color: p.muted))),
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
          );
        },
      ),
    );
  }
}
