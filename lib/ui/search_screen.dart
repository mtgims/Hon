import 'dart:async';

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/catalogue.dart' show CatalogueQuery, CatalogueSort, catalogueSource;
import '../core/models.dart';
import '../core/query.dart';
import '../core/settings.dart';
import '../core/l10n.dart';
import '../sources/source.dart';
import 'browse.dart';
import 'catalogue_screen.dart' show CatalogueGrid;
import 'kit/kit.dart';
import 'feed.dart';
import 'gallery_card.dart';
import 'lists.dart';
import 'picked_title.dart';
import 'tokens.dart';
import 'widgets.dart';
import 'navigation.dart';


/// Searched last this session.
String? lastSource;

/// Sends the words to every installed source.
const allSources = '*';

/// What a search field for [source] says.
String searchHint(String source) => switch (source) {
      allSources => tr('Search all sources'),
      catalogueSource => tr('Search the catalogue'),
      _ => tr('Search {site}', {'site': app.sources[source]?.name ?? ''}),
    };

/// The default if set, else the last one searched, else the first. May be [allSources]; empty
/// when nothing is installed.
String get searchTarget {
  bool ok(String? x) => x != null && (app.sources.containsKey(x) || x == allSources && app.sources.length > 1);
  final d = app.settings.s('search.source');
  if (ok(d)) return d;
  if (ok(lastSource)) return lastSource!;
  return app.sources.keys.firstOrNull ?? '';
}

/// For things that need one site: the first source when [searchTarget] is [allSources].
String get searchSource => switch (searchTarget) {
      allSources => app.sources.keys.firstOrNull ?? '',
      final s => s,
    };

String get searchTargetName => searchTarget == allSources ? tr('all sources') : app.sources[searchTarget]?.name ?? '';

FeedTab newSearch(String text) => FeedTab('', searchTarget, SearchQuery(text: text));

void openSearch(BuildContext c, String source, {List<String> include = const [], List<String> exclude = const []}) =>
    Navigator.of(c).push(MaterialPageRoute(
        builder: (_) => SearchScreen(
            initial: FeedTab('', app.sources.containsKey(source) ? source : searchSource,
                SearchQuery(include: [...include], exclude: [...exclude])))));


String describe(FeedTab t) {
  final q = t.query;
  final parts = [
    if (q.text.isNotEmpty) q.text,
    ...q.include.map((e) => '+$e'),
    ...q.exclude.map((e) => '−$e'),
    if (q.minPages > 0) '≥${q.minPages}p',
    if (q.maxPages > 0) '≤${q.maxPages}p',
    if (q.feed.isNotEmpty && q.feed != 'search') app.sources[t.source]?.feeds[q.feed] ?? q.feed,
    if (q.sort.isNotEmpty) app.sources[t.source]?.sorts[q.sort] ?? q.sort,
    if (app.sources[t.source] case final s?) for (final f in s.filters) ?s.filterChange(f, q),
  ];
  final name = switch (t.source) {
    allSources => tr('All sources'),
    catalogueSource => tr('Catalogue'),
    final s => app.sources[s]?.name ?? s,
  };
  return '$name: ${parts.isEmpty ? tr('everything') : parts.join('  ')}';
}

Widget feedFor(FeedTab t, {Key? key, ValueChanged<int?>? onTotal, VoidCallback? onCatalogue}) {
  if (t.source == allSources) return AllSourcesResults(t.query, key: key, onCatalogue: onCatalogue);
  final s = app.sources[t.source];
  if (s == null) return EmptyState(Icons.help_outline, tr('Unknown source'));
  return Feed((c, stop) => s.search(t.query, cursor: c, stop: stop), key: key, onTotal: onTotal);
}

class SearchScreen extends StatefulWidget {
  final FeedTab? initial;

  /// Opens with the keyboard up over saved and recent searches, [initial] not run yet.
  final bool focus;

  /// Runs [initial] as if typed, so links open and it goes into recent searches.
  final bool go;
  const SearchScreen({super.key, this.initial, this.focus = false, this.go = false});
  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  /// The search field's row, measured: the bar grows with the text size so the room under the
  /// field stays the same.
  double _fieldRow = 48;
  static const _aboveField = 10.0, _belowField = 4.0;
  late FeedTab tab = switch (widget.initial) {
    null => newSearch(''),
    FeedTab(source: catalogueSource, :final query) => newSearch(query.text),
    final t => t,
  };

  /// Whether the words go to the catalogue. [tab] stays what the sources are asked, and both
  /// keep their results, so going from one to the other asks nothing again.
  late bool catalogue = widget.initial?.source == catalogueSource && catalogueOn;

  /// The words the catalogue's results are for; null before its first search.
  late String? looked = catalogue && !widget.focus && !widget.go && tab.query.text.isNotEmpty ? tab.query.text : null;
  int lookups = 0;
  late final text = TextEditingController(text: tab.query.text);
  final focus = FocusNode();
  late bool ran = widget.initial != null && widget.initial!.source != catalogueSource && !widget.focus && !widget.go;
  late FeedTab shown = FeedTab.fromJson(tab.toJson()); // what the results belong to
  Timer? auto, typing;
  List<({Tag tag, int count})> tips = [];
  int run = 0, formGen = 0, tipSeq = 0;
  int? total;

  @override
  void initState() {
    super.initState();
    if (widget.initial == null) {
      nav.searchRequest.addListener(_requested);
      nav.searchFocusRequest.addListener(focus.requestFocus);
      nav.searchWords.addListener(_worded);
      // The request itself may have created the section.
      if (nav.searchRequest.value != null) WidgetsBinding.instance.addPostFrameCallback((_) => _requested());
    }
    if (widget.go) WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? _go() : null);
    if (widget.focus) WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? focus.requestFocus() : null);
  }

  @override
  void dispose() {
    nav.searchRequest.removeListener(_requested);
    nav.searchFocusRequest.removeListener(focus.requestFocus);
    nav.searchWords.removeListener(_worded);
    auto?.cancel();
    typing?.cancel();
    text.dispose();
    focus.dispose();
    super.dispose();
  }

  void _requested() {
    final r = nav.searchRequest.value;
    if (r == null || !mounted) return;
    nav.searchRequest.value = null;
    _use(r);
  }

  void _worded() {
    final words = nav.searchWords.value;
    if (words == null || !mounted) return;
    nav.searchWords.value = null;
    text.text = words;
    _go();
  }

  /// Searches again shortly after a filter changes, if the user wants that.
  void _changed() {
    setState(() {});
    auto?.cancel();
    if (!app.settings.b('search.auto')) return;
    auto = Timer(Delays.autoSearch, () => mounted ? _go(typed: false) : null);
  }

  void _go({bool typed = true}) {
    auto?.cancel();
    if (typed) _closeTips();
    tab.query.text = text.text.trim();
    if (!catalogue) lastSource = tab.source;
    if (!typed) return _show();
    // Pasted links and codes open directly. In the catalogue a number is a title.
    final order = [tab.source, ...app.sources.keys];
    for (final id in order) {
      if (RegExp(r'^#?\d+$').hasMatch(tab.query.text) && (catalogue || id != tab.source)) continue;
      final g = app.sources[id]?.parseLink(tab.query.text);
      if (g != null) return openDetail(context, g);
    }
    if (app.settings.b('search.history') && !(catalogue && tab.query.text.isEmpty)) {
      final snap = _asked;
      final d = describe(snap);
      app.settings.recent = [
        snap,
        ...app.settings.recent.where((r) => describe(r) != d),
      ].take(30).toList();
    }
    _show();
  }

  /// This search, to run again.
  FeedTab get _asked => catalogue ? FeedTab('', catalogueSource, SearchQuery(text: text.text.trim())) : FeedTab.fromJson(tab.toJson());

  Object get _sourcesView => ('sources', run);
  Object get _catalogueView => ('catalogue', lookups);

  bool get _showing => catalogue ? looked != null : ran;

  /// Goes to the catalogue or back to the sources, with the words as they are: results for them
  /// already there stay, others are asked for.
  void _lookIn(bool there) {
    if (there == catalogue) return;
    auto?.cancel();
    typing?.cancel();
    final words = text.text.trim(), showing = _showing;
    setState(() {
      tips = [];
      tipSeq++;
      catalogue = there;
    });
    final same = there ? looked == words : ran && shown.query.text == words;
    if (showing && !same) _go(typed: false);
  }

  void _show() {
    setState(() {
      if (catalogue) {
        looked = tab.query.text.isEmpty ? null : tab.query.text;
        lookups++;
        return;
      }
      shown = FeedTab.fromJson(tab.toJson());
      ran = true;
      run++;
      total = null;
    });
    _tellBox();
  }

  void _use(FeedTab t) {
    catalogue = t.source == catalogueSource && catalogueOn;
    tab = catalogue ? (newSearch(t.query.text)..source = tab.source) : FeedTab.fromJson(t.toJson());
    text.text = tab.query.text;
    formGen++;
    _go();
  }

  /// The sidebar's search box and this page's are one while both show: what's searched is in it.
  void _tellBox() {
    if (widget.initial == null) nav.searched.value = _showing ? text.text.trim() : '';
  }

  void _closeTips() {
    typing?.cancel();
    tipSeq++;
    tips = [];
    focus.unfocus();
  }

  /// Touch: tag suggestions for the last word typed.
  void _typed(String v) {
    typing?.cancel();
    final my = ++tipSeq;
    final word = v.trim().split(RegExp(r'\s+')).last;
    setState(() => tips = []);
    if (catalogue || !app.settings.b('search.suggest') || word.length < 2) return;
    typing = Timer(Delays.typing, () async {
      try {
        final r = await app.sources[tab.source]?.suggest(word) ?? const [];
        if (mounted && my == tipSeq) setState(() => tips = r);
      } catch (_) {
        // Suggestions are optional.
      }
    });
  }

  /// Replaces the word being typed with a tag filter.
  void _useTip(Tag t, {bool exclude = false}) {
    final words = text.text.trim().split(RegExp(r'\s+'))..removeLast();
    text.text = words.join(' ');
    final l = exclude ? tab.query.exclude : tab.query.include;
    if (!l.contains(t.key)) l.add(t.key);
    formGen++;
    _go();
  }

  Future<void> _filters() async {
    tab.query.text = text.text;
    final r = await editQuery(context, tab);
    if (r != null) _use(r);
  }

  void _clear() {
    setState(() {
      tab = newSearch('')..source = tab.source;
      text.clear();
      ran = false;
      looked = null;
      formGen++;
    });
    _tellBox();
  }

  Future<void> _save({required bool home}) async {
    tab.query.text = text.text.trim();
    final n = await promptText(context, home ? _keepLabel : tr('Save search'), initial: tab.name, help: tr('Name'));
    if (n == null || n.trim().isEmpty || !mounted) return;
    final t = _asked..name = n.trim();
    if (home) return keepAsFeed(context, t);
    app.settings.saved = [...app.settings.saved, t];
    toast(context, tr('Search saved'));
  }

  String get _keepLabel => feedsInBrowse ? tr('Pin to Browse') : tr('Add to Feeds');

  @override
  Widget build(BuildContext context) =>
      ListenableBuilder(listenable: Listenable.merge([app.settings, app.extensions]), builder: (c, _) => _build(c));

  Widget _build(BuildContext context) {
    final q = tab.query, desk = isDesktop(context), s = app.settings;
    if (app.sources.isEmpty) return Pane(title: tr('Search'), body: NoSources());
    if (!app.sources.containsKey(tab.source) && (tab.source != allSources || app.sources.length < 2)) {
      // Opened before any extension was installed, or this one was removed.
      tab.source = shown.source = searchSource;
    }
    if (!catalogueOn) catalogue = false;
    if (!desk) return _touch(context);
    final filterable = tab.source != allSources && !catalogue;
    final docked = filterable && s.b('search.panel');
    return BrowseBeside(
      view: catalogue ? _catalogueView : _sourcesView,
      on: _showing || docked,
      instead: docked ? _panel(context) : null,
      onPicked: docked ? () => s.set('search.panel', false) : null,
      builder: (context, beside, width) {
        final boxed = widget.initial == null && SidebarSearch.of(context), words = _showing ? (catalogue ? looked! : shown.query.text) : '';
        final n = _filterCount;
        final field = SearchBox(searchHint(_target),
            controller: text, focus: focus, width: 460, onSubmitted: (_) => _go(),
            suffix: IconButton(tooltip: tr('Clear search'), icon: const Icon(Icons.close, size: 16), onPressed: _clear));
        final tools = <Widget>[
          if (!catalogue) MenuButton(Icons.public, tr('Site'), label: _siteName, () => _sites((id) {
                setState(() {
                  tab.source = lastSource = id;
                  formGen++;
                });
                if (ran) _go();
              })),
          if (filterable)
            IconButton(
                tooltip: n == 0 ? tr('Filters') : tr('Filters ({n})', {'n': n}),
                isSelected: docked,
                icon: Badge(isLabelVisible: n > 0, label: Text('$n'), child: const Icon(Icons.tune, size: 20)),
                onPressed: width > 440 ? () => s.set('search.panel', !s.b('search.panel')) : _filters),
          ?_where(),
        ];
        final more = MenuButton(moreIcon(context), tr('More'), () => [
              MenuAct(tr('Save search'), () => _save(home: false), icon: Icons.saved_search),
              MenuAct(_keepLabel, catalogue ? null : () => _save(home: true), icon: Icons.dynamic_feed_outlined),
              MenuAct(tr('Refresh'), _showing ? () => nav.refreshSignal.value++ : null, icon: Icons.refresh),
              if (_showing) MenuAct(tr('Clear search'), _clear, icon: Icons.close),
              if (tab.source != allSources || catalogue) ...layoutActions(),
            ]);
        final oneRow = width >= 760;
        final chips = [
          for (final (list, sign) in [(q.include, '+'), (q.exclude, '−')])
            for (final t in [...list])
              InputChip(
                label: Text('$sign $t'),
                onDeleted: () {
                  list.remove(t);
                  formGen++;
                  _go();
                },
              ),
        ];
        final under = [
          if (!oneRow) Wrap(spacing: Gaps.wide, runSpacing: Gaps.min, crossAxisAlignment: WrapCrossAlignment.center, children: tools),
          if (!catalogue && chips.isNotEmpty) Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: chips),
        ];
        final results = _results(context);
        return Pane(
          clear: beside,
          title: words.isEmpty ? tr('Search') : '“$words”',
          heading: boxed ? null : Padding(padding: const EdgeInsets.fromLTRB(Pane.headingInset, 8, 0, 8), child: Align(alignment: AlignmentDirectional.centerStart, child: field)),
          subtitle: total == null || catalogue ? null : plural(total!, '1 result', '{n} results'),
          actions: [if (oneRow) for (final w in tools) Padding(padding: const EdgeInsets.only(right: 4), child: w), more],
          toolbar: under.isEmpty
              ? null
              : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  for (final (i, w) in under.indexed) Padding(padding: EdgeInsets.only(top: i == 0 ? 0 : 10), child: w),
                ]),
          body: !docked || beside
              ? results
              : Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Expanded(child: results),
                  SizedBox(width: math.min(s.d('search.panelWidth'), width / 2), child: _panel(context)),
                ]),
        );
      },
    );
  }

  String get _siteName => tab.source == allSources ? tr('All sources') : app.sources[tab.source]?.name ?? tab.source;

  String get _target => catalogue ? catalogueSource : tab.source;

  /// Sources or catalogue; none with the catalogue off.
  Widget? _where({bool pill = false}) => catalogueOn
      ? AppSegments<bool>(pill: pill, segments: [(false, tr('My sources')), (true, tr('Catalogue'))], selected: catalogue, onChanged: _lookIn)
      : null;

  Widget _results(BuildContext context) => IndexedStack(sizing: StackFit.expand, index: !_showing ? 0 : catalogue ? 2 : 1, children: [
        _showing ? const SizedBox() : _start(context),
        TickerMode(
          enabled: ran && !catalogue,
          child: ran ? PickList(view: _sourcesView, child: feedFor(shown, key: ValueKey(run), onTotal: (n) => setState(() => total = n), onCatalogue: () => _lookIn(true))) : const SizedBox(),
        ),
        TickerMode(
          enabled: catalogue,
          child: looked == null
              ? const SizedBox()
              : PickList(view: _catalogueView, child: CatalogueGrid(CatalogueQuery(sort: CatalogueSort.relevance, text: looked!), key: ValueKey(lookups))),
        ),
      ]);

  /// Every source, plus all of them at once when there are several.
  List<MenuAct> _sites(void Function(String id) pick) => [
        if (app.sources.length > 1) ...[
          MenuAct(tr('All sources'), () => pick(allSources), checked: tab.source == allSources, icon: Icons.travel_explore),
          const MenuAct.divider(),
        ],
        for (final x in sortedSources()) MenuAct(x.name, () => pick(x.id), checked: x.id == tab.source),
      ];

  int get _filterCount {
    final q = tab.query;
    final s = app.sources[tab.source];
    return q.include.length +
        q.exclude.length +
        [q.minPages > 0, q.maxPages > 0].where((x) => x).length +
        (s == null ? 0 : s.filters.where((f) => s.filterChange(f, q) != null).length);
  }

  Widget _touch(BuildContext context) {
    final q = tab.query, p = Palette(context), src = app.sources[tab.source];
    void pick(VoidCallback f) {
      setState(() {
        f();
        formGen++;
      });
      if (ran) _go(typed: false);
    }

    final sorts = src?.sorts ?? const {}, feeds = src?.feeds ?? const {};
    final n = _filterCount;
    // The pills' touch reaches past them, so the visible gaps come out at Gaps.min.
    final reach = PillButton.reach(context), pillsAbove = Gaps.min - _belowField - reach, pillsBelow = Gaps.min - reach;
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        titleSpacing: 0,
        toolbarHeight: _fieldRow + _aboveField + _belowField,
        title: Padding(
          padding: const EdgeInsets.only(top: _aboveField, bottom: _belowField),
          child: Measured((h) {
            if (h != _fieldRow) WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? setState(() => _fieldRow = h) : null);
          }, Row(children: [
          if (!hasPageBelow(context))
            const SizedBox(width: 16)
          else if (iosStyle(context))
            SizedBox(width: Glass.leadingWidth, child: glassBack(context))
          else
            const BackButton(),
          Expanded(
            child: LayoutBuilder(builder: (context, box) {
              final hint = searchHint(_target), style = Theme.of(context).textTheme.bodyLarge;
              return TextField(
              controller: text,
              focusNode: focus,
              textInputAction: TextInputAction.search,
              style: style,
              onChanged: _typed,
              onSubmitted: (_) => _go(),
              decoration: InputDecoration(
                // Between the two icons, when it fits (small phones, large text).
                hintText: measureText(context, hint, style, maxLines: 1).width > box.maxWidth - 2 * kMinInteractiveDimension ? tr('Search') : hint,
                isDense: true,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(Radii.xl), borderSide: BorderSide.none),
                enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(Radii.xl), borderSide: BorderSide.none),
                focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(Radii.xl), borderSide: BorderSide(color: p.s.primary, width: 1.5)),
                prefixIcon: const Icon(Icons.search, size: 21),
                suffixIcon: ListenableBuilder(
                  listenable: text,
                  builder: (_, _) => text.text.isEmpty && !_showing
                      ? const SizedBox()
                      : IconButton(
                          tooltip: tr('Clear search'),
                          icon: const Icon(Icons.close, size: 20),
                          onPressed: () {
                            tips = [];
                            tipSeq++;
                            _clear();
                          }),
                ),
              ),
            );
            }),
          ),
          if (iosStyle(context)) const SizedBox(width: 8),
          barActions(context, [
            MenuButton(moreIcon(context), tr('Options'), () => [
                  MenuAct(tr('Save this search'), () => _save(home: false), icon: Icons.saved_search),
                  MenuAct(_keepLabel, catalogue ? null : () => _save(home: true), icon: Icons.dynamic_feed_outlined),
                  MenuAct(tr('Refresh'), _showing ? () => nav.refreshSignal.value++ : null, icon: Icons.refresh),
                  ...layoutActions(),
                ]),
          ]),
          SizedBox(width: iosStyle(context) ? Glass.margin : 4),
        ])),
        ),
      ),
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SizedBox(
          height: pillsAbove + 40 + 2 * reach + pillsBelow,
          child: ListView(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.fromLTRB(16, pillsAbove, 16, pillsBelow),
              children: [
            for (final w in [
              ?_where(pill: true),
              if (!catalogue) ...[
              MenuButton(Icons.public, tr('Site'), label: _siteName, pill: true, () => _sites((id) => pick(() => tab.source = lastSource = id))),
              if (tab.source != allSources) PillButton(Icons.tune, n == 0 ? tr('Filters') : '${tr('Filters')}  $n', _filters, on: n > 0, menu: false),
              if (feeds.isNotEmpty)
                MenuButton(Icons.list, tr('List'), label: feeds[q.feed] ?? feeds.values.first, pill: true, () => [
                      for (final (i, e) in feeds.entries.indexed)
                        MenuAct(e.value, () => pick(() => q.feed = e.key), checked: e.key == q.feed || (i == 0 && !feeds.containsKey(q.feed))),
                    ]),
              if (sorts.isNotEmpty)
                MenuButton(Icons.sort, tr('Sort'), label: sorts[q.sort] ?? sorts.values.first, pill: true, () => [
                      for (final (i, e) in sorts.entries.indexed)
                        MenuAct(e.value, () => pick(() => q.sort = e.key), checked: e.key == q.sort || (i == 0 && !sorts.containsKey(q.sort))),
                    ]),
              for (final (list, sign) in [(q.include, ''), (q.exclude, '−')])
                for (final t in [...list])
                  InputChip(
                    label: Text('$sign$t'),
                    side: BorderSide.none,
                    backgroundColor: sign.isEmpty ? p.s.secondaryContainer : p.s.errorContainer,
                    onDeleted: () => pick(() => list.remove(t)),
                    // Tapping toggles between must have and must not have.
                    onPressed: () => pick(() {
                      list.remove(t);
                      (identical(list, q.include) ? q.exclude : q.include).add(t);
                    }),
                  ),
              ],
            ])
              Padding(padding: const EdgeInsets.only(right: 8), child: Center(child: w)),
          ]),
        ),
        Expanded(
          child: Stack(children: [
            Positioned.fill(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      if (total != null && ran && !catalogue)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(18, 0, 18, 4),
                          child: Text(plural(total!, '1 result', '{n} results'), style: Theme.of(context).textTheme.bodySmall?.copyWith(color: p.muted)),
                        ),
                      Expanded(child: _results(context)),
                    ]),
            ),
            ListenableBuilder(
              listenable: Listenable.merge([focus, text]),
              builder: (context, _) =>
                  focus.hasFocus && text.text.trim().isNotEmpty ? Positioned.fill(child: TextFieldTapRegion(child: _suggestions(context))) : const SizedBox(),
            ),
          ]),
        ),
      ]),
    );
  }

  Widget _suggestions(BuildContext context) {
    final p = Palette(context), v = text.text.trim();
    final past = [
      for (final t in [...app.settings.saved, ...app.settings.recent])
        if ('${t.name} ${describe(t)}'.toLowerCase().contains(v.toLowerCase())) t
    ];
    return Material(
      color: p.page,
      child: ListView(padding: withBarRoom(context, const EdgeInsets.only(bottom: 24)), keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag, children: [
        ListTile(
            leading: const Icon(Icons.search),
            title: Text(tr('Search “{text}”', {'text': v}), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
            onTap: _go),
        // Browse's search also finds the sources themselves.
        if (!catalogue && tab.source == allSources)
          for (final src in sortedSources().where((x) => x.name.toLowerCase().contains(v.toLowerCase())).take(3))
            ListTile(
              leading: sourceIcon(src, size: 28),
              title: Text(tr('Open {site}', {'site': src.name}), maxLines: 1, overflow: TextOverflow.ellipsis),
              onTap: () => openSource(context, src),
            ),
        for (final f in tips)
          ListTile(
            leading: Icon(Icons.sell_outlined, color: p.s.primary),
            title: Text(f.tag.name),
            subtitle: Text([f.tag.ns, if (f.count > 0) '${f.count}'].join('  ·  ')),
            trailing: IconButton(
                tooltip: tr('Must not have'), icon: const Icon(Icons.remove_circle_outline), onPressed: () => _useTip(f.tag, exclude: true)),
            onTap: () => _useTip(f.tag),
          ),
        for (final t in past.take(6))
          ListTile(
            leading: Icon(Icons.history, color: p.muted),
            title: Text(t.name.isEmpty ? describe(t) : t.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            onTap: () => _use(t),
          ),
      ]),
    );
  }

  Widget _panel(BuildContext context) {
    final p = Palette(context);
    return Container(
      decoration: BoxDecoration(color: p.sidebar, border: Border(left: BorderSide(color: p.border))),
      child: Material(type: MaterialType.transparency, child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
          child: Row(children: [
            Expanded(child: Text(tr('Filters'), style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700))),
            TextButton(
                onPressed: () => setState(() {
                      tab.query = SearchQuery(text: text.text.trim());
                      formGen++;
                      if (ran) _changed();
                    }),
                child: Text(tr('Reset'))),
            IconButton(tooltip: tr('Close'), icon: const Icon(Icons.close, size: 20), onPressed: () => app.settings.set('search.panel', false)),
          ]),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: withBarRoom(context, const EdgeInsets.fromLTRB(16, 4, 16, 16)),
            child: QueryForm(tab, key: ValueKey(formGen), showText: false, showSource: false, onChanged: _changed),
          ),
        ),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(border: Border(top: BorderSide(color: p.border))),
          child: FilledButton.icon(icon: const Icon(Icons.search, size: 18), label: Text(tr('Apply filters')), onPressed: _go),
        ),
      ])),
    );
  }

  Widget _start(BuildContext context) {
    final saved = app.settings.saved, recent = app.settings.recent;
    if (saved.isEmpty && recent.isEmpty) {
      return EmptyState(Icons.search, tr('Saved and recent searches show here'));
    }
    Widget row(FeedTab t, IconData i, {String? title, required VoidCallback remove}) => InkWell(
          onTap: () => _use(t),
          child: Padding(
            padding: EdgeInsets.fromLTRB(16, isDesktop(context) ? 6 : 10, 8, isDesktop(context) ? 6 : 10),
            child: Row(children: [
              Icon(i, size: 18, color: Palette(context).muted),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  if (title != null) Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
                  Text(describe(t), maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: title == null ? null : TextStyle(color: Palette(context).muted)),
                ]),
              ),
              IconButton(tooltip: tr('Remove'), icon: const Icon(Icons.close, size: 16), onPressed: remove),
            ]),
          ),
        );
    return SingleChildScrollView(
      padding: withBarRoom(context, EdgeInsets.all(isDesktop(context) ? 24 : 16)),
      child: Align(
        alignment: columnAlign(context),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: Column(children: [
            if (saved.isNotEmpty)
              Section(title: tr('Saved searches'), children: [
                for (final (i, t) in saved.indexed)
                  row(t, Icons.bookmark_outline, title: t.name, remove: () => app.settings.editSaved(saved, [...saved]..removeAt(i))),
              ]),
            if (recent.isNotEmpty)
              Section(
                title: tr('Recent searches'),
                trailing: TextButton(onPressed: () => app.settings.recent = [], child: Text(tr('Clear all'))),
                children: [
                  for (final (i, t) in recent.indexed) row(t, Icons.history, remove: () => app.settings.recent = [...recent]..removeAt(i)),
                ],
              ),
          ]),
        ),
      ),
    );
  }
}

/// Returns the edited copy, or null when cancelled.
Future<FeedTab?> editQuery(BuildContext context, FeedTab t, {bool withName = false}) {
  final w = QueryEditor(FeedTab.fromJson(t.toJson()), withName: withName);
  return isDesktop(context)
      ? showDialog<FeedTab>(
          animationStyle: Motion.popup,
          context: context,
          builder: (_) => Dialog(
              clipBehavior: Clip.antiAlias,
              child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 680, maxHeight: 760), child: w)))
      : showPanel<FeedTab>(context, builder: (_) => w);
}

class QueryEditor extends StatefulWidget {
  final FeedTab tab;
  final bool withName;
  const QueryEditor(this.tab, {super.key, this.withName = false});
  @override
  State<QueryEditor> createState() => _QueryEditorState();
}

class _QueryEditorState extends State<QueryEditor> {
  int gen = 0;

  @override
  Widget build(BuildContext context) {
    final t = widget.tab, p = Palette(context);
    final touch = !isDesktop(context);
    return Scaffold(
      backgroundColor: touch ? p.sidebar : p.card,
      body: SafeArea(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Container(
            padding: const EdgeInsets.fromLTRB(20, 10, 12, 10),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.border))),
            child: Row(children: [
              Expanded(
                  child: Text(widget.withName ? tr('Edit tab') : t.source == allSources ? tr('Filters for all sources') : tr('Filters for {site}', {'site': app.sources[t.source]?.name ?? t.source}),
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700))),
              TextButton(
                  onPressed: () => setState(() {
                        t.query = SearchQuery();
                        gen++;
                      }),
                  child: Text(tr('Reset'))),
              IconButton(tooltip: tr('Close'), icon: const Icon(Icons.close, size: 20), onPressed: () => Navigator.pop(context)),
            ]),
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              // From Search, the source is the one picked there.
              child: QueryForm(t, key: ValueKey(gen), showName: widget.withName, showSource: widget.withName, onChanged: () => setState(() {})),
            ),
          ),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(border: Border(top: BorderSide(color: p.border))),
            child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              if (!touch) ...[
                TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
                const SizedBox(width: 8),
              ],
              Expanded(
                flex: touch ? 1 : 0,
                child: FilledButton(
                    style: touch ? FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)) : null,
                    onPressed: () => Navigator.pop(context, t),
                    child: Text(widget.withName ? tr('Save') : tr('Search'))),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// Edits [tab] in place.
class QueryForm extends StatefulWidget {
  final FeedTab tab;
  final bool showName, showText, showSource;
  final VoidCallback onChanged;
  const QueryForm(this.tab, {super.key, this.showName = false, this.showText = true, this.showSource = true, required this.onChanged});
  @override
  State<QueryForm> createState() => _QueryFormState();
}

class _QueryFormState extends State<QueryForm> {
  FeedTab get t => widget.tab;
  SearchQuery get q => t.query;
  Source? get src => app.sources[t.source];

  void _set(VoidCallback f) {
    setState(f);
    widget.onChanged();
  }

  Widget _label(String s) => Padding(
        padding: const EdgeInsets.only(top: 18, bottom: 6),
        child: Text(s, style: Theme.of(context).textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700)),
      );

  Widget _num(String hint, int v, void Function(int) set) => Expanded(
        child: TextFormField(
          initialValue: v == 0 ? '' : '$v',
          keyboardType: TextInputType.number,
          decoration: InputDecoration(hintText: hint),
          onChanged: (s) => _set(() => set(int.tryParse(s) ?? 0)),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final feeds = src?.feeds ?? const {}, sorts = src?.sorts ?? const {};
    Widget choices(Map<String, String> m, String v, void Function(String) set) => Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: [
          for (final (i, e) in m.entries.indexed)
            ChoiceChip(label: Text(e.value), selected: e.key == v || (i == 0 && !m.containsKey(v)), onSelected: (_) => _set(() => set(e.key))),
        ]);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (widget.showName) ...[
        _label(tr('Name')),
        TextFormField(initialValue: t.name, onChanged: (v) => t.name = v),
      ],
      if (widget.showSource) ...[
        _label(tr('Source')),
        Align(
          alignment: Alignment.centerLeft,
          child: MenuButton(Icons.public, tr('Source'), label: t.source == allSources ? tr('All sources') : src?.name ?? t.source, pill: true, () => [
                if (app.sources.length > 1) MenuAct(tr('All sources'), () => _set(() => t.source = allSources), checked: t.source == allSources),
                for (final s in app.sources.values) MenuAct(s.name, () => _set(() => t.source = s.id), checked: s.id == t.source),
              ]),
        ),
      ],
      if (widget.showText) ...[
        _label(tr('Text')),
        TextFormField(
          initialValue: q.text,
          decoration: InputDecoration(helperText: tr("Sent as is: the site's own search syntax works")),
          onChanged: (v) => q.text = v,
        ),
      ],
      _label(tr('Must have')),
      TagListField(tr('Add a tag'), q.include, Icons.add, source: t.source, onChanged: widget.onChanged),
      _label(tr('Must not have')),
      TagListField(tr('Add a tag'), q.exclude, Icons.add, source: t.source, onChanged: widget.onChanged),
      if (feeds.isNotEmpty) ...[
        _label(tr('List')),
        choices(feeds, q.feed, (v) => q.feed = v),
      ],
      if (sorts.isNotEmpty) ...[
        _label(tr('Sort')),
        choices(sorts, q.sort, (v) => q.sort = v),
      ],
      _label(tr('Pages')),
      Row(children: [
        _num(tr('From'), q.minPages, (v) => q.minPages = v),
        const Padding(padding: EdgeInsets.symmetric(horizontal: 10), child: Text('to')),
        _num(tr('Any'), q.maxPages, (v) => q.maxPages = v),
      ]),
      for (final f in src?.filters ?? const <SearchFilter>[]) ..._filter(src!, f),
    ]);
  }

  List<Widget> _filter(Source src, SearchFilter f) {
    final v = src.filterValue(f, q);
    void set(Object? x) => _set(() => q.filters = {...q.filters, f.key: x});
    final help = f.help.isEmpty
        ? const <Widget>[]
        : [Padding(padding: const EdgeInsets.only(bottom: 6), child: Text(f.help, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Palette(context).muted)))];
    switch (f.type) {
      case 'toggle':
        return [
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: Text(f.label, style: Theme.of(context).textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700))),
            AppSwitch(label: f.label, value: v == true, onChanged: set),
          ]),
          if (help.isNotEmpty) ...help,
        ];
      case 'select':
        return [
          _label(f.label),
          ...help,
          Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: [
            for (final o in f.options) ChoiceChip(label: Text(o.label), selected: o.value == v, onSelected: (_) => set(o.value)),
          ]),
        ];
      case 'multiselect':
        final chosen = v is List ? v : const [];
        return [
          Row(children: [
            Expanded(child: _label(f.label)),
            if (f.options.length > 3) ...[
              TextButton(onPressed: () => set([for (final o in f.options) o.value]), child: Text(tr('All', const {}, 'options'))),
              TextButton(onPressed: () => set(<String>[]), child: Text(tr('None'))),
            ],
          ]),
          ...help,
          Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: [
            for (final o in f.options)
              FilterChip(
                label: Text(o.label),
                selected: chosen.contains(o.value),
                onSelected: (on) => set([for (final x in f.options) if (x.value == o.value ? on : chosen.contains(x.value)) x.value]),
              ),
          ]),
        ];
      default:
        final number = f.type == 'number';
        return [
          _label(f.label),
          TextFormField(
            initialValue: v == null ? '' : '$v',
            keyboardType: number ? TextInputType.number : null,
            decoration: InputDecoration(helperText: f.help.isEmpty ? null : f.help),
            onChanged: (s) => set(number ? num.tryParse(s.trim()) : s),
          ),
        ];
    }
  }
}

class TagListField extends StatefulWidget {
  final String label;
  final List<String> tags;
  final IconData icon;
  final String? source; // whose tags to suggest
  final VoidCallback? onChanged;
  const TagListField(this.label, this.tags, this.icon, {super.key, this.source, this.onChanged});
  @override
  State<TagListField> createState() => _TagListFieldState();
}

class _TagListFieldState extends State<TagListField> {
  final c = TextEditingController();
  Timer? debounce;
  List<({Tag tag, int count})> found = [];
  int seq = 0;

  @override
  void dispose() {
    debounce?.cancel();
    c.dispose();
    super.dispose();
  }

  void _add(String s) {
    s = s.trim();
    if (s.isEmpty) return;
    setState(() {
      if (!widget.tags.contains(s)) widget.tags.add(s);
      c.clear();
      found = [];
    });
    widget.onChanged?.call();
  }

  void _typed(String s) {
    debounce?.cancel();
    seq++;
    if (!app.settings.b('search.suggest') || s.trim().length < 2) {
      setState(() => found = []);
      return;
    }
    final my = seq;
    debounce = Timer(Delays.typing, () async {
      try {
        final r = await app.sources[widget.source]?.suggest(s.trim()) ?? const [];
        if (mounted && my == seq) setState(() => found = r);
      } catch (_) {
        // Suggestions are optional; typing a tag by hand always works.
      }
    });
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          TextField(
            controller: c,
            decoration: InputDecoration(
              hintText: tr('{field}, or namespace:tag', {'field': widget.label}),
              suffixIcon: IconButton(icon: Icon(widget.icon), tooltip: tr('Add'), onPressed: () => _add(c.text)),
            ),
            onChanged: _typed,
            onSubmitted: _add,
          ),
          if (found.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: TextFieldTapRegion(
                child: Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: [
                  for (final f in found)
                    ActionChip(label: Text(f.count > 0 ? '${f.tag.key}  ${f.count}' : f.tag.key), onPressed: () => _add(f.tag.key)),
                ]),
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Wrap(spacing: Gaps.min, runSpacing: Gaps.min, children: [
              for (final t in [...widget.tags])
                InputChip(label: Text(t), onDeleted: () {
                setState(() => widget.tags.remove(t));
                widget.onChanged?.call();
              }),
            ]),
          ),
        ]),
      );
}
