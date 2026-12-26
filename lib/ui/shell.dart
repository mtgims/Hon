import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/telemetry.dart';
import '../platform/telemetry_hooks.dart';
import '../core/downloads.dart';
import '../core/query.dart';
import '../core/settings.dart';
import '../core/shelf.dart';
import '../core/l10n.dart';
import '../core/notices.dart';
import '../extensions/update_notices.dart';
import 'about_screen.dart';
import 'blacklist_screen.dart';
import 'kit/kit.dart';
import 'extensions_screen.dart';
import 'library_screen.dart';
import 'history_screen.dart';
import 'catalogue_screen.dart';
import 'library_folder.dart';
import 'downloads_screen.dart';
import 'lists.dart';
import 'new_chapters_screen.dart';
import 'search_screen.dart';
import 'save_banner.dart';
import 'settings_screen.dart';
import 'shelf_ui.dart';
import 'tokens.dart';
import 'widgets.dart';
import 'navigation.dart';
import 'page_keys.dart';

Map<String, (String, IconData, Widget)> get sections => {
  'home': (tr('Browse'), Icons.explore_outlined, HomeScreen()),
  'feeds': (tr('Feeds'), Icons.dynamic_feed_outlined, FeedsScreen()),
  'search': (tr('Search'), Icons.search, SearchScreen()),
  'favorites': (tr('Favorites'), Icons.favorite_outline, FavoritesScreen()),
  'library': (tr('Library'), Icons.collections_bookmark_outlined, LibraryScreen()),
  'updates': (tr('Updates'), Icons.new_releases_outlined, NewChaptersScreen()),
  'downloads': (tr('Downloads'), Icons.download_outlined, DownloadsScreen()),
  'history': (tr('History'), Icons.history, HistoryScreen()),
  'blacklist': (tr('Filters'), Icons.filter_alt_outlined, BlacklistScreen()),
  'extensions': (tr('Extensions'), Icons.extension_outlined, ExtensionsScreen()),
  'settings': (tr('Settings'), Icons.settings_outlined, SettingsScreen()),
};

Map<String, String> get _groupOf => {
  'home': tr('Browse'), 'feeds': tr('Browse'), 'search': tr('Browse'), 'favorites': tr('Collection'), 'library': tr('Collection'),
  'history': tr('Collection'), 'updates': tr('Collection'), 'downloads': tr('Collection'), 'blacklist': tr('Customize'), 'extensions': tr('Customize'), 'settings': tr('Customize'),
};

/// Each section has its own Navigator, so switching back returns to the same page.

/// Shown as counts on the bar's icons.
const _counted = {'downloads', 'updates', 'extensions'};

const _filled = <String, IconData>{
  'home': Icons.explore, 'feeds': Icons.dynamic_feed, 'search': Icons.search, 'favorites': Icons.favorite, 'library': Icons.collections_bookmark, 'updates': Icons.new_releases, 'downloads': Icons.download,
  'history': Icons.history, 'blacklist': Icons.filter_alt, 'extensions': Icons.extension, 'settings': Icons.settings,
};

/// On desktop its way in is the sidebar's box, so it needs no entry in the navigation.
bool get _searchIsSection => onDesktop || app.settings.nav.contains('search');

/// In Search, or over Browse when Search isn't in the navigation.
void searchFor(FeedTab t) {
  if (!_searchIsSection) return openBrowseSearch(t);
  if (nav.current == 'search') nav.keys['search']!.currentState?.popUntil((r) => r.isFirst);
  nav.searchRequest.value = t;
  nav.go('search');
}

/// In the search already open, with its site and filters; else in Search if it's shown, else all sources.
void searchText(String text) {
  if (onDesktop && nav.current == 'search') {
    nav.keys['search']!.currentState?.popUntil((r) => r.isFirst);
    nav.searchWords.value = text;
    return;
  }
  searchFor(app.settings.nav.contains('search') ? newSearch(text) : FeedTab('', app.sources.length > 1 ? allSources : searchSource, SearchQuery(text: text)));
}

/// Search over Browse (or wherever the user is, without Browse): runs [t], or opens empty to
/// search all sources.
void openBrowseSearch([FeedTab? t]) {
  final at = app.settings.nav.contains('home') ? 'home' : nav.current;
  if (at == 'home') nav.go('home');
  // Browse's navigator may not exist until the next frame.
  WidgetsBinding.instance.addPostFrameCallback((_) {
    final initial = t ?? FeedTab('', app.sources.length > 1 ? allSources : searchSource, SearchQuery());
    nav.keys[at]!.currentState?.push(MaterialPageRoute<void>(builder: (_) => SearchScreen(initial: initial, focus: t == null, go: t != null)));
  });
  WidgetsBinding.instance.ensureVisualUpdate();
}

/// Search key on touch or with the sidebar folded, and iOS's search button.
void openSearchAnywhere() {
  if (!_searchIsSection) return openBrowseSearch();
  nav.go('search');
  nav.searchFocusRequest.value++;
}


class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  final _heroes = {for (final k in sections.keys) k: HeroController()};
  final _bars = {for (final k in sections.keys) k: ShowBarsOnNavigation()};
  // Keep the same Navigator widgets: a new one rebuilds every page in it from scratch, and the
  // shell rebuilds whenever a sheet or dialog closes or a setting changes.
  final _sections = <String, Widget>{};
  final _searchFocus = FocusNode();
  final _searchText = TextEditingController();
  final _inner = <String>{}; // sections with something to go back to
  late final _notices = UpdateNotices(app.updates);
  late final _extNotices = ExtensionUpdateNotices(app.extensions, ask: askReach(context));
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    nav.restart();
    HardwareKeyboard.instance.addHandler(_key);
    nav.searched.addListener(_showSearched);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (app.persist && !app.settings.languageAsked && mounted) await askLanguage(context);
      // Only a new install: `about.seen` is set at the end of every first start.
      if (app.persist && app.settings.raw('about.seen') == null && !app.settings.adultAsked && mounted) await askAdult(context);
      if (app.persist && mounted) await checkLibraryFolder(context);
      if (mounted) await checkWhatsNew(context);
    });
    app.updates.addListener(_tellUpdate);
    app.extensions.addListener(_tellExtensions);
    _life = AppLifecycleListener(onResume: () {
      unawaited(app.updates.resumed());
      unawaited(app.extensions.checkIfDue());
    }, onHide: app.updates.hidden);
    // After the first frame and What's new, so it never slows startup.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (app.extensions.repos.isNotEmpty) {
        unawaited(Future<void>.delayed(
            const Duration(seconds: 5), () => mounted ? app.extensions.checkIfDue(every: const Duration(minutes: 10)) : null));
      }
      if (!app.updates.supported) return;
      final info = await AppInfo.get();
      await Future<void>.delayed(const Duration(seconds: 3));
      if (mounted) await app.updates.start(info.version);
    });
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_key);
    app.updates.removeListener(_tellUpdate);
    app.extensions.removeListener(_tellExtensions);
    _life.dispose();
    _searchFocus.dispose();
    nav.searched.removeListener(_showSearched);
    _searchText.dispose();
    super.dispose();
  }

  void _tellUpdate() => _tell(_notices.next, () => openSettings('Hon updates'));
  void _tellExtensions() => _tell(_extNotices.next, openExtensions);

  void _tell(Notice? Function() next, VoidCallback open) {
    if (!mounted) return;
    final to = ScaffoldMessenger.maybeOf(context);
    if (to == null) return;
    var after = false;
    for (var n = next(); n != null; n = next()) {
      showToast(to, n.message, n.shown, action: (n.label, n.run ?? open), after: after);
      after = true;
    }
  }

  bool _key(KeyEvent e) {
    if (e is! KeyDownEvent || isModifier(e.logicalKey)) return false;
    final chord = chordOf(e);
    bool on(String a) => app.settings.keysFor(a).contains(chord);
    if (on('app.fullscreen')) {
      AppWindow.toggle();
      return true;
    }
    if (!rootIsCurrent) return false;
    if (typingInField) {
      if (e.logicalKey == LogicalKeyboardKey.escape) {
        FocusManager.instance.primaryFocus?.unfocus();
        return true;
      }
      // Plain keys go to the text field.
      final h = HardwareKeyboard.instance;
      final fn = RegExp(r'^F\d+$').hasMatch(keyName(e.logicalKey));
      if (!h.isControlPressed && !h.isAltPressed && !h.isMetaPressed && !fn) return false;
    }
    final order = app.settings.nav;
    if (HardwareKeyboard.instance.isControlPressed) {
      final n = int.tryParse(keyName(e.logicalKey));
      if (n != null && n >= 1 && n <= order.length) {
        nav.go(order[n - 1]);
        return true;
      }
    }
    if (e.logicalKey == LogicalKeyboardKey.escape && nav.escape()) return true;
    if (on('app.search')) {
      _focusSearch();
    } else if (on('app.back')) {
      nav.back();
    } else if (on('app.refresh')) {
      nav.refreshSignal.value++;
    } else if (on('app.sidebar')) {
      app.settings.set('side.mode', _collapsed(context) ? 'full' : 'icons');
    } else if (on('app.settings')) {
      nav.go('settings');
    } else if (on('app.blacklist')) {
      nav.go('blacklist');
    } else if (on('app.zoomIn')) {
      zoomGrid(context, 1);
    } else if (on('app.zoomOut')) {
      zoomGrid(context, -1);
    } else {
      return false;
    }
    return true;
  }

  void _showSearched() => _searchText.text = nav.searched.value;

  void _focusSearch() {
    if (_collapsed(context) || !isDesktop(context)) {
      openSearchAnywhere();
    } else {
      _searchFocus.requestFocus();
      _searchText.selection = TextSelection(baseOffset: 0, extentOffset: _searchText.text.length);
    }
  }

  bool _collapsed(BuildContext c) => switch (app.settings.s('side.mode')) {
        'full' => false,
        'icons' => true,
        _ => MediaQuery.sizeOf(c).width < 900,
      };

  Widget _body() => SaveBanner(child: _sectionsStack());

  Widget _sectionsStack() => IndexedStack(
        index: sections.keys.toList().indexOf(nav.current),
        children: [
          for (final e in sections.entries)
            nav.visited.contains(e.key)
                ? TickerMode(
                    enabled: e.key == nav.current,
                    // Hidden sections' buttons stay out of page transitions above the shell: two
                    // floating buttons in two sections clashed when the reader opened.
                    child: HeroMode(
                    enabled: e.key == nav.current,
                    child: _sections[e.key] ??= NotificationListener<NavigationNotification>(
                      onNotification: (n) {
                        if (_inner.contains(e.key) != n.canHandlePop) {
                          n.canHandlePop ? _inner.add(e.key) : _inner.remove(e.key);
                          // Can arrive mid-build.
                          WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? setState(() {}) : null);
                          WidgetsBinding.instance.ensureVisualUpdate();
                        }
                        return true; // the route below answers for the whole shell
                      },
                      child: Navigator(
                        key: nav.keys[e.key],
                        // Tab goes on from a page to the sidebar rather than round in the page.
                        routeTraversalEdgeBehavior: isDesktop(context) ? TraversalEdgeBehavior.parentScope : kDefaultRouteTraversalEdgeBehavior,
                        observers: [_heroes[e.key]!, _bars[e.key]!, if (Telemetry.on) TelemetryHooks.pagesFor(e.key)],
                        onGenerateRoute: (_) => MaterialPageRoute(builder: (_) => e.value.$3),
                      ),
                    ),
                    ),
                  )
                : const SizedBox(),
        ],
      );

  @override
  Widget build(BuildContext context) {
    rootIsCurrent = ModalRoute.of(context)?.isCurrent ?? true;
    return ListenableBuilder(
      listenable: Listenable.merge([app.settings, nav]),
      builder: (context, _) {
        final order = app.settings.nav;
        if (!order.contains(nav.current) && !(onDesktop && nav.current == 'search')) {
          nav.current = order.first;
          nav.visited.add(nav.current);
        }
        final desk = isDesktop(context), to = desk ? null : _backTo(order);
        return PopScope(
          canPop: !_inner.contains(nav.current) && to == null,
          onPopInvokedWithResult: (didPop, _) async {
            if (didPop) return;
            final handled = _inner.contains(nav.current) && await (nav.keys[nav.current]!.currentState?.maybePop() ?? Future.value(false));
            if (handled || !mounted) return;
            final t = _backTo(app.settings.nav);
            if (t == null) return;
            if (nav.trail.isNotEmpty) nav.trail.removeLast();
            nav.go(t, back: true);
          },
          child: desk ? _desktop(context, order) : _touch(context, order),
        );
      },
    );
  }

  /// Null leaves the app.
  String? _backTo(List<String> order) {
    final first = order.first;
    final to = switch (app.settings.s('nav.back')) {
      'exit' => null,
      'previous' => nav.trail.where(order.contains).lastOrNull ?? first,
      _ => first,
    };
    return to == nav.current ? null : to;
  }

  Widget _desktop(BuildContext context, List<String> order) => Listener(
        onPointerDown: (e) {
          if (e.buttons & kBackMouseButton != 0 && rootIsCurrent) nav.back();
        },
        child: Scaffold(
          body: Row(children: [
            Sidebar(order: order, collapsed: _collapsed(context), focus: _searchFocus, text: _searchText),
            Expanded(child: SidebarSearch(shown: !_collapsed(context), child: _body())),
          ]),
        ),
      );

  Widget _touch(BuildContext context, List<String> order) {
    final size = MediaQuery.sizeOf(context);
    final style = switch (app.settings.s('nav.style')) {
      // iPadOS puts the tab bar on top in any orientation.
      'auto' when isTablet(context) && size.width >= 600 => 'top',
      'auto' when size.width >= 640 && size.height < 600 && !iosStyle(context) => 'rail',
      'auto' => 'bottom',
      // The sidebar is 300 wide, which left a phone's page too narrow.
      'sidebar' when size.width < 660 => 'rail',
      final v => v,
    };
    final labels = app.settings.b('nav.labels');
    if (style == 'top' || style == 'sidebar') {
      return ListenableBuilder(
        listenable: Listenable.merge([app.downloads, app.library, app.updates, app.shelf, app.extensions]),
        builder: (context, _) => style == 'top'
            ? Scaffold(
                body: Column(children: [
                  _TopBar(order: order),
                  Expanded(child: MediaQuery.removePadding(context: context, removeTop: true, child: _body())),
                ]),
              )
            : Scaffold(
                body: Row(children: [
                  _TouchSidebar(order: order),
                  Expanded(child: MediaQuery.removePadding(context: context, removeLeft: true, child: _body())),
                ]),
              ),
      );
    }
    if (style == 'rail') {
      return Scaffold(
        body: SafeArea(
          child: Row(children: [
            LayoutBuilder(
              builder: (_, box) => SingleChildScrollView(
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: box.maxHeight),
                  child: IntrinsicHeight(
                    child: NavigationRail(
                      labelType: labels ? NavigationRailLabelType.all : NavigationRailLabelType.none,
                      selectedIndex: order.indexOf(nav.current),
                      onDestinationSelected: (i) => nav.go(order[i]),
                      destinations: [
                        for (final n in order)
                          NavigationRailDestination(
                              icon: Tooltip(message: sections[n]!.$1, child: Icon(sections[n]!.$2)), label: Text(sections[n]!.$1)),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const VerticalDivider(width: 1),
            Expanded(child: _body()),
          ]),
        ),
      );
    }
    if (iosStyle(context)) {
      // One blur pass for the tab bar and any glass a page floats over its content.
      return BackdropGroup(
        child: _underBar(
          context,
          _IosTabBar.heightOf(context),
          ListenableBuilder(
            listenable: Listenable.merge([app.downloads, app.library, app.updates, app.shelf, app.extensions]),
            builder: (context, _) => _IosTabBar(order: order),
          ),
        ),
      );
    }
    // Five fit on a phone bar; the rest go under More. Fewer below 64 px a slot (small phones,
    // large App size), where labels like "Downloads" broke over two lines.
    final slots = (MediaQuery.sizeOf(context).width / 64).floor().clamp(3, 5);
    final bar = order.length <= slots ? order : order.take(slots - 1).toList();
    final rest = order.skip(bar.length).toList();
    final idx = bar.indexOf(nav.current);
    // NavigationBar adds the bottom inset to its height.
    final room = (NavigationBarTheme.of(context).height ?? 80) + MediaQuery.paddingOf(context).bottom;
    return _underBar(
        context,
        room,
        ListenableBuilder(
          listenable: Listenable.merge([app.downloads, app.shelf, app.extensions]),
          builder: (context, _) {
            final open = app.downloads.tasks.where((t) => t.status != DlStatus.done).length;
            String badgeOf(Iterable<String> ns) => !app.settings.b('nav.badges')
                ? ''
                : ns.where(_counted.contains).map(sectionBadge).firstWhere((b) => b.isNotEmpty, orElse: () => '');
            Widget icon(IconData i, Iterable<String> ns) {
              final b = badgeOf(ns);
              return Badge(isLabelVisible: b.isNotEmpty, label: Text(b), child: Icon(i));
            }
            // NavigationBar shares its width out equally, and draws labels at no more than 1.3 times
            // their size; a label smaller still when a word of it wouldn't fit.
            final mq = MediaQuery.of(context);
            final slotWidth = (mq.size.width - mq.padding.horizontal) / (bar.length + (rest.isEmpty ? 0 : 1));
            final labelScale = mq.textScaler.clamp(maxScaleFactor: 1.3);
            Widget slot(String label, Widget destination) => MediaQuery(
                data: mq.copyWith(textScaler: wordsFit(context, label, Theme.of(context).textTheme.labelMedium, slotWidth, base: labelScale)),
                child: destination);
            return NavigationBar(
              labelBehavior: labels ? NavigationDestinationLabelBehavior.alwaysShow : NavigationDestinationLabelBehavior.alwaysHide,
              selectedIndex: idx < 0 ? bar.length : idx,
              onDestinationSelected: (i) {
                if (i < bar.length) return nav.go(bar[i]);
                // From More, the last of the bar's slots.
                final b = context.findRenderObject() as RenderBox;
                final slot = b.size.width / (bar.length + 1);
                showActions(context, at: b.localToGlobal(Offset(b.size.width - slot / 2, 0)), [
                  for (final n in rest)
                    MenuAct(sections[n]!.$1, () => nav.go(n),
                        icon: n == nav.current ? _filled[n] : sections[n]!.$2,
                        checked: n == nav.current,
                        hint: switch (n) {
                          'downloads' when open > 0 => '$open',
                          'blacklist' when !app.settings.b('bl.enabled') => 'off',
                          'blacklist' when app.settings.rules.isNotEmpty => '${app.settings.rules.length}',
                          'library' when libraryCount(app.shelf) > 0 => '${libraryCount(app.shelf)}',
                          _ => '',
                        }),
                  const MenuAct.divider(),
                  MenuAct(tr('Customize this bar'), () => openSettings('Navigation'), icon: Icons.tune),
                ]);
              },
              destinations: [
                for (final n in bar)
                  slot(
                      sections[n]!.$1,
                      NavigationDestination(
                          icon: icon(sections[n]!.$2, [n]),
                          selectedIcon: icon(_filled[n]!, [n]),
                          label: sections[n]!.$1)),
                if (rest.isNotEmpty)
                  slot(
                      idx < 0 ? sections[nav.current]!.$1 : tr('More'),
                      NavigationDestination(
                          icon: icon(Icons.more_horiz, rest),
                          selectedIcon: icon(_filled[nav.current] ?? Icons.more_horiz, rest),
                          label: idx < 0 ? sections[nav.current]!.$1 : tr('More'))),
              ],
            );
          },
        ));
  }

  /// Pages run under the bar, which floats over them and folds while scrolling, so they keep
  /// their size. Lists leave [BarRoom] at their end instead.
  Widget _underBar(BuildContext context, double room, Widget bar) => Scaffold(
        extendBody: true,
        // extendBody would pad the page by the bar's height, which changes every frame as it folds.
        body: Builder(builder: (c) {
          final mq = MediaQuery.of(c);
          return MediaQuery(
            data: mq.copyWith(padding: mq.padding.copyWith(bottom: 0)),
            child: BarRoom(
              height: room,
              inset: MediaQuery.viewPaddingOf(context).bottom,
              child: NotificationListener<Notification>(onNotification: (n) => barsFollowScroll(n, room), child: _body()),
            ),
          );
        }),
        bottomNavigationBar: HidingBar(child: bar),
      );
}

/// Long-press or right-click on a section.
List<MenuAct> sectionMenu(String n, List<String> order) {
  final s = app.settings;
  return [
    MenuAct.header(sections[n]!.$1),
    if (n == 'home' && feedsInBrowse || n == 'feeds') MenuAct(tr('Customize feeds…'), () => openSettings('Feeds'), icon: Icons.tab),
    if (n == 'library') MenuAct(tr('Rescan folder'), app.library.rescan, icon: Icons.refresh),
    if (n == 'downloads')
      MenuAct(app.downloads.paused ? tr('Resume all') : tr('Pause all'), () => app.downloads.setPaused(!app.downloads.paused),
          icon: app.downloads.paused ? Icons.play_arrow : Icons.pause),
    if (n == 'downloads' && app.downloads.tasks.any((t) => t.status != DlStatus.done))
      MenuAct(tr('Cancel all downloads…'), () => cancelAllDownloads(null), icon: Icons.cancel_outlined, danger: true),
    if (n == 'blacklist')
      MenuAct(s.b('bl.enabled') ? tr('Turn off all filtering') : tr('Turn filtering on'), () => s.set('bl.enabled', !s.b('bl.enabled')),
          icon: Icons.power_settings_new),
    if (n != 'settings' && order.length > 2) MenuAct(tr('Hide this section'), () => s.nav = [...order]..remove(n), icon: Icons.visibility_off_outlined),
    MenuAct(tr('Customize navigation…'), () => openSettings('Navigation'), icon: Icons.tune),
  ];
}

String sectionBadge(String n) {
  final s = app.settings;
  return switch (n) {
    'downloads' => switch (app.downloads.tasks.where((t) => t.status != DlStatus.done).length) { 0 => '', final c => '$c' },
    'updates' => switch (app.shelf.unseen) { 0 => '', final c => '$c' },
    'library' => switch (libraryCount(app.shelf)) { 0 => '', final n => '$n' },
    'blacklist' => !s.b('bl.enabled') ? 'off' : s.rules.isEmpty ? '' : '${s.rules.length}',
    'settings' => app.updates.wantsAttention ? '1' : '',
    'extensions' => app.extensions.checking ? '' : switch (app.extensions.pending.length) { 0 => '', final c => '$c' },
    _ => '',
  };
}

class Sidebar extends StatelessWidget {
  final List<String> order;
  final bool collapsed;
  final FocusNode focus;
  final TextEditingController text;
  const Sidebar({super.key, required this.order, required this.collapsed, required this.focus, required this.text});

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), s = app.settings;
    // Groups follow the user's section order.
    final groups = <String, List<String>>{};
    for (final n in [...order, if (nav.current == 'search' && !order.contains('search')) 'search']) {
      // Its box is above.
      if (n != 'search' || collapsed) groups.putIfAbsent(_groupOf[n]!, () => []).add(n);
    }
    final top = [for (final g in groups.keys) if (g != 'Customize') g];
    final saved = s.b('side.saved') && !collapsed ? s.saved : const <FeedTab>[];
    return FocusTraversalGroup(policy: SidebarFocus(), child: Container(
      width: collapsed ? 60 : s.d('side.width'),
      decoration: BoxDecoration(color: p.sidebar, border: Border(right: BorderSide(color: p.border))),
      child: Material(
        type: MaterialType.transparency,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (collapsed)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: IconButton(tooltip: tr('Expand sidebar (Ctrl+B)'), icon: const Icon(Icons.menu), onPressed: () => s.set('side.mode', 'full')),
            )
          else
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
              child: SearchBox(
                '${tr('Search')}  ${s.keysFor('app.search').firstOrNull ?? ''}',
                controller: text,
                focus: focus,
                width: 400,
                onSubmitted: (v) => v.trim().isEmpty ? _openSearch() : searchText(v.trim()),
                suffix: IconButton(tooltip: tr('Search with filters'), icon: const Icon(Icons.tune, size: 18), onPressed: () {
                  s.set('search.panel', true);
                  _openSearch();
                }),
              ),
            ),
          Expanded(
            child: ListView(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8), children: [
              for (final g in top) ...[
                if (s.b('side.groups') && !collapsed) _heading(context, g) else const SizedBox(height: 8),
                for (final n in groups[g]!) ...[
                  _section(context, n),
                  if (n == 'home' && !collapsed && s.b('side.feeds') && browseTabbed)
                    for (final i in browseTabs())
                      if (i == Navigation.sourcesTab)
                        _sourcesItem(context)
                      else if (Navigation.catalogueIndex(i) case final c?)
                        _catalogueItem(context, c)
                      else
                        _feed(context, i, s.tabs[i], 'home'),
                  if (n == 'feeds' && !collapsed && s.b('side.feeds'))
                    for (final i in feedTabs()) _feed(context, i, s.tabs[i], 'feeds'),
                  if (n == 'library' && !collapsed && s.b('side.categories')) _categories(context),
                ],
              ],
              if (saved.isNotEmpty) ...[
                _heading(context, tr('Saved searches')),
                for (final (i, t) in saved.indexed)
                  SideItem(
                    icon: Icons.bookmark_outline,
                    label: t.name,
                    tooltip: describe(t),
                    onTap: () => searchFor(t),
                    onMenu: (at) => showActions(context, at: at, [
                      MenuAct.header(t.name),
                      MenuAct(tr('Open'), () => searchFor(t), icon: Icons.open_in_new),
                      MenuAct(tr('Edit…'), () async {
                        final r = await editQuery(context, t, withName: true);
                        if (r != null) s.saved = [...s.saved]..[i] = r;
                      }, icon: Icons.edit_outlined),
                      MenuAct(feedsInBrowse ? tr('Pin to Browse') : tr('Add to Feeds'), () => keepAsFeed(context, t), icon: Icons.dynamic_feed_outlined),
                      const MenuAct.divider(),
                      MenuAct(tr('Delete'), () => forgetSearch(context, i), icon: Icons.delete_outline, danger: true),
                    ]),
                  ),
              ],
            ]),
          ),
          if (groups['Customize'] case final List<String> c) ...[
            Divider(height: 1, color: p.border),
            Padding(
              padding: const EdgeInsets.all(8),
              child: Column(children: [for (final n in c) _section(context, n)]),
            ),
          ],
        ]),
      ),
    ));
  }

  void _openSearch() => nav.go('search');

  Widget _heading(BuildContext context, String t) => Padding(
        padding: const EdgeInsets.fromLTRB(10, 14, 10, 4),
        child: Text(t.toUpperCase(),
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: Palette(context).muted, fontWeight: FontWeight.w700, letterSpacing: .8)),
      );

  Widget _section(BuildContext context, String n) {
    final s = app.settings;
    final feedsShown = n == 'home' && !collapsed && s.b('side.feeds') && browseTabbed && browseTabs().isNotEmpty ||
        n == 'feeds' && !collapsed && s.b('side.feeds') && feedTabs().isNotEmpty ||
        n == 'library' && !collapsed && s.b('side.categories');
    final folds = collapsed
        ? null
        : switch (n) {
            'home' when browseTabbed && browseTabs().isNotEmpty => 'side.feeds',
            'feeds' when feedTabs().isNotEmpty => 'side.feeds',
            'library' => 'side.categories',
            _ => null,
          };
    Widget item({String badge = '', double? progress}) => SideItem(
          icon: sections[n]!.$2,
          label: sections[n]!.$1,
          hint: order.take(9).contains(n) ? 'Ctrl+${order.indexOf(n) + 1}' : '',
          collapsed: collapsed,
          selected: nav.current == n && !feedsShown,
          parent: nav.current == n && feedsShown,
          badge: s.b('side.badges') ? badge : '',
          progress: progress,
          open: folds == null ? null : s.b(folds),
          onFold: folds == null ? null : () => s.set(folds, !s.b(folds)),
          onTap: () => nav.go(n),
          onMenu: (at) => showActions(context, at: at, sectionMenu(n, order)),
        );
    return switch (n) {
      'downloads' => ListenableBuilder(
          listenable: Listenable.merge([app.downloads, app.downloads.progressPart]),
          builder: (_, _) {
            final open = app.downloads.tasks.where((t) => t.status != DlStatus.done);
            final run = open.where((t) => t.status == DlStatus.running);
            final total = run.fold<int>(0, (a, t) => a + t.gallery.pages);
            return item(
                badge: open.isEmpty ? '' : '${open.length}',
                progress: total == 0 ? null : run.fold<int>(0, (a, t) => a + t.done) / total);
          }),
      'updates' => ListenableBuilder(
          listenable: app.shelf, builder: (_, _) => item(badge: switch (app.shelf.unseen) { 0 => '', final n => '$n' })),
      'library' => ListenableBuilder(
          listenable: Listenable.merge([app.library, app.shelf]),
          builder: (_, _) => item(badge: switch (libraryCount(app.shelf)) { 0 => '', final n => '$n' })),
      'blacklist' => item(badge: !s.b('bl.enabled') ? 'off' : s.rules.isEmpty ? '' : '${s.rules.length}'),
      'settings' => ListenableBuilder(listenable: app.updates, builder: (_, _) => item(badge: app.updates.wantsAttention ? '1' : '')),
      'extensions' => ListenableBuilder(listenable: app.extensions, builder: (_, _) => item(badge: sectionBadge(n))),
      _ => item(),
    };
  }

  Widget _categories(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([app.shelf, nav.libraryTab, app.settings]),
        builder: (context, _) {
          final at = shownCategory();
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (final c in libraryTabs())
              SideItem(
                label: tabLabel(c),
                indent: true,
                selected: nav.current == 'library' && c == at,
                onTap: () {
                  nav.libraryTab.value = c.id;
                  nav.go('library');
                },
                onMenu: (pos) => showActions(context, at: pos, categoryActions(context, c)),
              ),
            SideItem(icon: Icons.add, label: tr('New category'), indent: true, onTap: () => newCategory(context)),
          ]);
        },
      );

  Widget _sourcesItem(BuildContext context) => ListenableBuilder(
        listenable: nav.homeTab,
        builder: (context, _) => SideItem(
          label: tr('Sources'),
          indent: true,
          selected: nav.current == 'home' && shownBrowseTab() == Navigation.sourcesTab,
          onTap: () {
            nav.homeTab.value = Navigation.sourcesTab;
            nav.go('home');
          },
          onMenu: (at) => showActions(context, at: at, [
            MenuAct(tr('Customize feeds…'), () => openSettings('Feeds'), icon: Icons.tab),
          ]),
        ),
      );

  /// One of the catalogue's tabs, in Browse.
  Widget _catalogueItem(BuildContext context, int c) => ListenableBuilder(
        listenable: nav.homeTab,
        builder: (context, _) => SideItem(
          label: browseTabName(Navigation.catalogueTab(c)),
          indent: true,
          selected: nav.current == 'home' && shownBrowseTab() == Navigation.catalogueTab(c),
          onTap: () {
            nav.homeTab.value = Navigation.catalogueTab(c);
            nav.go('home');
          },
          onMenu: (at) => showActions(context, at: at, catalogueTabActions(context, c)),
        ),
      );

  /// One of the user's feeds, in Browse or Feeds.
  Widget _feed(BuildContext context, int i, FeedTab t, String section) {
    final sel = section == 'home' ? nav.homeTab : nav.feedsTab;
    return ListenableBuilder(
        listenable: sel,
        builder: (context, _) => SideItem(
          label: t.name,
          tooltip: describe(t),
          indent: true,
          selected: nav.current == section && (section == 'home' ? shownBrowseTab() : shownFeedTab()) == i,
          onTap: () {
            sel.value = i;
            nav.go(section);
          },
          onMenu: (at) => showActions(context, at: at, [
            MenuAct.header(t.name),
            MenuAct(tr('Edit…'), () async {
              final r = await editQuery(context, t, withName: true);
              if (r != null) app.settings.tabs = [...app.settings.tabs]..[i] = r;
            }, icon: Icons.edit_outlined),
            MenuAct(tr('Duplicate'), () => app.settings.tabs = [...app.settings.tabs]..insert(i + 1, FeedTab.fromJson(t.toJson())..name = '${t.name} copy'),
                icon: Icons.copy),
            MenuAct(tr('Move up'), i == 0 ? null : () {
              final l = [...app.settings.tabs];
              l.insert(i - 1, l.removeAt(i));
              app.settings.tabs = l;
              if (sel.value == i) sel.value = i - 1;
            }, icon: Icons.arrow_upward),
            const MenuAct.divider(),
            MenuAct(tr('Remove'), () => removeFeed(context, i), icon: Icons.delete_outline, danger: true),
          ]),
        ),
      );
  }
}

class SideItem extends StatelessWidget {
  final IconData? icon;
  final String label, hint, badge;
  final String? tooltip;
  final bool collapsed, selected, parent, indent;
  final double? progress;

  /// Whether what's under it shows; null when there's nothing to fold.
  final bool? open;
  final VoidCallback? onFold;
  final VoidCallback onTap;
  final void Function(Offset at)? onMenu;
  const SideItem({
    super.key, this.icon, required this.label, this.hint = '', this.badge = '', this.tooltip,
    this.collapsed = false, this.selected = false, this.parent = false, this.indent = false,
    this.progress, this.open, this.onFold, required this.onTap, this.onMenu,
  });

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), text = Theme.of(context).textTheme;
    final fg = selected ? p.s.onPrimaryContainer : p.s.onSurface;
    final tip = collapsed ? [label, if (hint.isNotEmpty) '($hint)'].join(' ') : tooltip ?? hint;
    return SidebarStop(selected: selected, child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Tooltip(
        message: tip,
        waitDuration: Duration(milliseconds: collapsed ? 200 : 700),
        child: Semantics(
          selected: selected,
          child: Material(
            color: selected ? p.s.primaryContainer : Colors.transparent,
            borderRadius: BorderRadius.circular(Radii.sm),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              onSecondaryTapUp: onMenu == null ? null : (d) => onMenu!(d.globalPosition),
              child: SizedBox(
                height: indent ? 32 : 38,
                child: Stack(alignment: Alignment.centerLeft, children: [
                  Padding(
                    padding: EdgeInsets.only(left: collapsed ? 0 : indent ? 42 : 10, right: collapsed ? 0 : 8),
                    child: collapsed
                        ? Center(
                            child: Badge(
                                isLabelVisible: badge.isNotEmpty, label: Text(badge),
                                child: Icon(icon, size: 21, color: selected ? fg : p.muted)))
                        : Row(children: [
                            if (icon != null) ...[
                              Icon(icon, size: 19, color: selected ? fg : parent ? p.s.primary : p.muted),
                              const SizedBox(width: 12),
                            ],
                            Expanded(
                              child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
                                  style: text.bodyMedium?.copyWith(
                                      color: indent && !selected ? p.muted : fg,
                                      fontWeight: selected || parent ? FontWeight.w600 : FontWeight.w500)),
                            ),
                            if (badge.isNotEmpty)
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
                                decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(Radii.pill)),
                                child: Text(badge, style: text.labelSmall?.copyWith(color: p.s.onSurface)),
                              ),
                            if (open case final open?)
                              IconButton(
                                tooltip: open ? tr('Collapse {section}', {'section': label}) : tr('Expand {section}', {'section': label}),
                                style: IconButton.styleFrom(
                                    fixedSize: const Size.square(28), minimumSize: Size.zero, padding: EdgeInsets.zero, foregroundColor: p.muted),
                                iconSize: 20,
                                icon: Icon(open ? Icons.expand_more : Icons.chevron_right),
                                onPressed: onFold,
                              ),
                          ]),
                  ),
                  if (progress != null)
                    Positioned(left: 0, right: 0, bottom: 0, child: ProgressBar(value: progress, height: 2)),
                ]),
              ),
            ),
          ),
        ),
      ),
    ));
  }
}

void toggleSidebar() => app.settings.set('nav.style', app.settings.s('nav.style') == 'sidebar' ? 'auto' : 'sidebar');

Widget _sidebarButton(BuildContext context, {required bool open}) => IconButton(
      tooltip: open ? tr('Hide sidebar') : tr('Show sidebar'),
      icon: Transform.flip(flipX: true, child: Icon(open ? Icons.view_sidebar : Icons.view_sidebar_outlined)),
      onPressed: toggleSidebar,
    );

/// The iOS style's glass circle around a bar button.
Widget _ios(BuildContext context, Widget button) => iosStyle(context) ? GlassGroup([button], blur: false) : button;

/// Tablets: floating tab bar on top like iPadOS. Sections that don't fit are in the sidebar;
/// Settings sits at the end.
class _TopBar extends StatelessWidget {
  final List<String> order;
  const _TopBar({required this.order});

  @override
  Widget build(BuildContext context) {
    final p = Palette(context);
    final tabs = [for (final n in order) if (n != 'settings') n];
    final settingsBadge = sectionBadge('settings');
    return Material(
      color: p.page,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
          child: Row(children: [
            _ios(context, _sidebarButton(context, open: false)),
            const SizedBox(width: 8),
            Expanded(child: _Tabs(tabs: tabs)),
            const SizedBox(width: 8),
            _ios(context, IconButton(
              tooltip: tr('Settings'),
              isSelected: nav.current == 'settings',
              onPressed: () => nav.go('settings'),
              style: IconButton.styleFrom(
                  backgroundColor: nav.current == 'settings' ? p.s.primary.withValues(alpha: .16) : null,
                  foregroundColor: nav.current == 'settings' ? p.s.primary : null),
              icon: Badge(isLabelVisible: settingsBadge.isNotEmpty, smallSize: 8, child: const Icon(Icons.settings_outlined)),
              selectedIcon: Badge(isLabelVisible: settingsBadge.isNotEmpty, smallSize: 8, child: const Icon(Icons.settings)),
            )),
          ]),
        ),
      ),
    );
  }
}

class _Tabs extends StatelessWidget {
  final List<String> tabs;
  const _Tabs({required this.tabs});

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final text = Theme.of(context).textTheme, s = app.settings;
        final labels = s.b('nav.labels');
        final wideStyle = text.labelLarge!.copyWith(fontWeight: FontWeight.w600);
        final tallStyle = text.labelSmall!.copyWith(fontWeight: FontWeight.w600);
        double measure(String n, TextStyle st) => measureText(context, sections[n]!.$1, st, maxLines: 1).width;
        // Icon beside the label when everything fits, like iPadOS; icon above it when tight; then only
        // as many tabs as fit.
        final room = box.maxWidth - 8;
        final wide = [for (final n in tabs) labels ? 22 + 8 + measure(n, wideStyle) + 32 : 56.0];
        final tall = [for (final n in tabs) labels ? math.max(measure(n, tallStyle), 24.0) + 22 : 56.0];
        double sum(Iterable<double> l) => l.fold(0, (a, b) => a + b);
        final beside = sum(wide) <= room;
        final widths = beside ? wide : tall;
        var shown = tabs.length;
        while (shown > 1 && sum(widths.take(shown)) > room) {
          shown--;
        }
        return Center(
          child: BackdropGroup(
            child: glass(
              context,
              const StadiumBorder(),
              padding: const EdgeInsets.all(4),
              shadow: .18,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                for (final n in tabs.take(shown)) _tab(context, n, beside: beside, labels: labels, style: beside ? wideStyle : tallStyle),
              ]),
            ),
          ),
        );
      });

  Widget _tab(BuildContext context, String n, {required bool beside, required bool labels, required TextStyle style}) {
    final p = Palette(context), on = nav.current == n, fg = on ? p.s.primary : p.s.onSurface;
    final badge = app.settings.b('nav.badges') ? sectionBadge(n) : '';
    final icon = Badge(
      isLabelVisible: badge.isNotEmpty && _counted.contains(n),
      label: Text(badge),
      child: Icon(on ? _filled[n] : sections[n]!.$2, size: 22, color: fg),
    );
    final label = Text(sections[n]!.$1, maxLines: 1, style: style.copyWith(color: fg));
    return Semantics(
      selected: on,
      button: true,
      label: sections[n]!.$1,
      excludeSemantics: true,
      child: Builder(
        builder: (c) => InkWell(
          customBorder: const StadiumBorder(),
          onTap: () => nav.go(n),
          onLongPress: () {
            haptic();
            showActions(c, sectionMenu(n, app.settings.nav));
          },
          child: AnimatedContainer(
            duration: Motion.of(Motion.medium),
            curve: Curves.easeOut,
            constraints: BoxConstraints(minHeight: beside || !labels ? 44 : 52, minWidth: 56),
            padding: EdgeInsets.symmetric(horizontal: beside ? 16 : 11),
            decoration: ShapeDecoration(color: on ? p.s.primary.withValues(alpha: .16) : Colors.transparent, shape: const StadiumBorder()),
            child: !labels
                ? Center(widthFactor: 1, child: icon)
                : beside
                    ? Row(mainAxisSize: MainAxisSize.min, children: [icon, const SizedBox(width: 8), label])
                    : Column(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, children: [icon, const SizedBox(height: 2), label]),
          ),
        ),
      ),
    );
  }
}

/// Tablets: the tab bar opened into a floating sidebar with every section and saved searches.
class _TouchSidebar extends StatelessWidget {
  final List<String> order;
  const _TouchSidebar({required this.order});

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), s = app.settings, text = Theme.of(context).textTheme, pad = MediaQuery.paddingOf(context);
    final groups = <String, List<String>>{};
    for (final n in order) {
      groups.putIfAbsent(_groupOf[n]!, () => []).add(n);
    }
    Widget heading(String t) => Padding(
          padding: const EdgeInsets.fromLTRB(14, 18, 14, 6),
          child: Text(t, style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700, color: p.muted)),
        );
    return Padding(
      padding: EdgeInsets.fromLTRB(10 + pad.left, 10 + pad.top, 0, 10 + pad.bottom),
      child: Container(
        width: 300,
        decoration: BoxDecoration(
          color: p.s.surfaceContainerLow,
          borderRadius: BorderRadius.circular(Radii.xl),
          border: Border.all(color: p.border.withValues(alpha: .6)),
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: .16), blurRadius: 18, offset: const Offset(0, 4))],
        ),
        child: Material(
          type: MaterialType.transparency,
          child: MediaQuery.removePadding(
            context: context,
            removeTop: true,
            removeBottom: true,
            removeLeft: true,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                child: Row(children: [_sidebarButton(context, open: true)]),
              ),
              Expanded(
                child: ListView(padding: const EdgeInsets.fromLTRB(10, 0, 10, 12), children: [
                  for (final g in groups.entries) ...[
                    if (s.b('side.groups')) heading(g.key) else const SizedBox(height: 8),
                    for (final n in g.value)
                      _SidebarRow(
                        icon: nav.current == n ? _filled[n]! : sections[n]!.$2,
                        label: sections[n]!.$1,
                        badge: s.b('side.badges') ? sectionBadge(n) : '',
                        selected: nav.current == n,
                        onTap: () => nav.go(n),
                        menu: () => sectionMenu(n, order),
                      ),
                  ],
                  if (s.b('side.saved') && s.saved.isNotEmpty) ...[
                    heading(tr('Saved searches')),
                    for (final (i, t) in s.saved.indexed)
                      _SidebarRow(
                        icon: Icons.bookmark_outline,
                        label: t.name.isEmpty ? describe(t) : t.name,
                        onTap: () => searchFor(t),
                        menu: () => [
                          MenuAct.header(t.name),
                          MenuAct(feedsInBrowse ? tr('Pin to Browse') : tr('Add to Feeds'), () => keepAsFeed(context, t), icon: Icons.dynamic_feed_outlined),
                          MenuAct(tr('Delete'), () => forgetSearch(context, i), icon: Icons.delete_outline, danger: true),
                        ],
                      ),
                  ],
                ]),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

class _SidebarRow extends StatelessWidget {
  final IconData icon;
  final String label, badge;
  final bool selected;
  final VoidCallback onTap;
  final List<MenuAct> Function() menu;
  const _SidebarRow({required this.icon, required this.label, this.badge = '', this.selected = false, required this.onTap, required this.menu});

  @override
  Widget build(BuildContext context) {
    final p = Palette(context), text = Theme.of(context).textTheme;
    final fg = selected ? p.s.onPrimaryContainer : p.s.onSurface;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Semantics(
        selected: selected,
        child: Material(
          color: selected ? p.s.primaryContainer : Colors.transparent,
          borderRadius: BorderRadius.circular(Radii.md),
          clipBehavior: Clip.antiAlias,
          child: Builder(
            builder: (c) => InkWell(
              onTap: onTap,
              onLongPress: () {
                haptic();
                showActions(c, menu());
              },
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Row(children: [
                    Icon(icon, size: 23, color: selected ? fg : p.s.primary),
                    const SizedBox(width: 14),
                    Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodyLarge?.copyWith(color: fg, fontWeight: selected ? FontWeight.w600 : null))),
                    if (badge.isNotEmpty) Text(badge, style: text.bodyMedium?.copyWith(color: selected ? fg : p.muted)),
                  ]),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// iPhone: tab bar floating near the bottom with Search as its own button at the end, like iOS.
/// Sections that don't fit go under More.
class _IosTabBar extends StatelessWidget {
  final List<String> order;
  const _IosTabBar({required this.order});

  static double _height(BuildContext context, bool flat) => flat ? 44.0 : (app.settings.b('nav.labels') ? 56.0 : 50.0);

  /// From the top of the pill to the bottom of the screen.
  static double heightOf(BuildContext context) =>
      6 + _height(context, MediaQuery.sizeOf(context).height < 500) + math.max(8.0, MediaQuery.paddingOf(context).bottom);

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        final p = Palette(context), text = Theme.of(context).textTheme, s = app.settings;
        // The pill keeps its height, so its labels grow only so far with the text size, as iOS's own do.
        final labels = s.b('nav.labels'), scaler = MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.4);
        // Landscape: slim bar, icon beside the label.
        final flat = MediaQuery.sizeOf(context).height < 500;
        final style = (flat ? text.labelMedium! : text.labelSmall!).copyWith(fontWeight: FontWeight.w600, fontSize: flat ? null : 10.5);
        // Search, or Browse's search when Search isn't shown.
        final search = (order.contains('search') || order.contains('home')) && order.length > 2;
        final tabs = [for (final n in order) if (!search || n != 'search') n];
        double width(String label) {
          if (!labels) return 58;
          // As wide as the label is drawn when its tab is the current one.
          final w = measureText(context, label, style.copyWith(fontWeight: FontWeight.w700), maxLines: 1, textScaler: scaler).width;
          return flat ? 22 + 6 + w + 26 : math.max(w + 18, 62);
        }

        final height = _height(context, flat);
        final room = box.maxWidth - 28 - 8 - (search ? height + 10 : 0);
        double sum(Iterable<String> l) => l.fold(0, (a, n) => a + width(sections[n]!.$1));
        // More shows the name of the page opened from it, so it keeps room for the longest.
        double moreFor(Iterable<String> rest) => rest.fold(width(tr('More')), (a, n) => math.max(a, width(sections[n]!.$1)));
        var bar = tabs;
        if (sum(tabs) > room || (!flat && tabs.length > 5)) {
          bar = [];
          for (final n in tabs) {
            if (bar.length >= 4 && !flat) break;
            if (sum([...bar, n]) + moreFor(tabs.skip(bar.length + 1)) > room) break;
            bar.add(n);
          }
          if (bar.isEmpty) bar = [tabs.first];
        }
        final rest = tabs.skip(bar.length).toList();
        // Slots share the bar by what their labels need, not equally.
        int share(double w) => (w * 10).round();
        final current = nav.current;
        final inRest = rest.contains(current);
        Widget item(String label, IconData icon, bool on, VoidCallback tap, {VoidCallback? hold, String badge = ''}) {
          final fg = on ? p.s.primary : p.s.onSurface;
          final i = Badge(isLabelVisible: badge.isNotEmpty, label: Text(badge), child: Icon(icon, size: flat ? 20 : 24, color: fg));
          // The label stays in the text colour: the accent on its tint is too faint to read at this size.
          final l = Text(label,
              maxLines: 1, overflow: TextOverflow.fade, softWrap: false, textScaler: scaler, style: style.copyWith(color: p.s.onSurface, fontWeight: on ? FontWeight.w700 : null));
          return Semantics(
            selected: on,
            button: true,
            label: label,
            excludeSemantics: true,
            child: InkWell(
              customBorder: const StadiumBorder(),
              onTap: tap,
              onLongPress: hold,
              child: AnimatedContainer(
                duration: Motion.of(Motion.medium),
                curve: Curves.easeOut,
                height: height - 8,
                padding: EdgeInsets.symmetric(horizontal: flat ? 13 : 6),
                decoration: ShapeDecoration(color: on ? p.s.primary.withValues(alpha: .15) : Colors.transparent, shape: const StadiumBorder()),
                child: !labels
                    ? Center(widthFactor: 1, child: i)
                    : flat
                        ? Row(mainAxisSize: MainAxisSize.min, children: [i, const SizedBox(width: 6), l])
                        : Column(mainAxisAlignment: MainAxisAlignment.center, children: [i, const SizedBox(height: 1), l]),
              ),
            ),
          );
        }

        Widget tab(String n) => Builder(
              builder: (c) => item(sections[n]!.$1, current == n ? _filled[n]! : sections[n]!.$2, current == n, () => nav.go(n),
                  hold: () {
                    haptic();
                    showActions(c, sectionMenu(n, s.nav));
                  },
                  badge: s.b('nav.badges') && _counted.contains(n) ? sectionBadge(n) : ''),
            );

        final moreTab = Builder(
          builder: (c) => item(
            inRest ? sections[current]!.$1 : tr('More'),
            inRest ? _filled[current]! : Icons.more_horiz,
            inRest,
            () => showActions(c, [
              for (final n in rest)
                MenuAct(sections[n]!.$1, () => nav.go(n),
                    icon: n == current ? _filled[n] : sections[n]!.$2, checked: n == current, hint: s.b('nav.badges') ? sectionBadge(n) : ''),
              const MenuAct.divider(),
              MenuAct(tr('Customize this bar'), () => openSettings('Navigation'), icon: Icons.tune),
            ]),
            badge: !s.b('nav.badges') ? '' : rest.where(_counted.contains).map(sectionBadge).firstWhere((b) => b.isNotEmpty, orElse: () => ''),
          ),
        );

        // Its blur shares the shell's BackdropGroup with the page's glass.
        return Material(
          type: MaterialType.transparency,
          child: SafeArea(
            top: false,
            minimum: const EdgeInsets.only(bottom: 8),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 6, 14, 0),
              child: Row(mainAxisAlignment: flat ? MainAxisAlignment.center : MainAxisAlignment.spaceBetween, children: [
                Flexible(
                  child: glass(
                    context,
                    const StadiumBorder(),
                    height: height,
                    padding: const EdgeInsets.all(4),
                    child: Row(mainAxisSize: flat ? MainAxisSize.min : MainAxisSize.max, children: [
                      for (final n in bar) flat ? tab(n) : Expanded(flex: share(width(sections[n]!.$1)), child: tab(n)),
                      if (rest.isNotEmpty) flat ? moreTab : Expanded(flex: share(moreFor(rest)), child: moreTab),
                    ]),
                  ),
                ),
                if (search) ...[
                  const SizedBox(width: 10),
                  glass(
                    context,
                    const CircleBorder(),
                    width: height,
                    height: height,
                    child: Builder(
                      builder: (c) => IconButton(
                        tooltip: sections['search']!.$1,
                        isSelected: current == 'search',
                        onPressed: openSearchAnywhere,
                        style: IconButton.styleFrom(
                          backgroundColor: current == 'search' ? p.s.primary.withValues(alpha: .15) : null,
                          foregroundColor: current == 'search' ? p.s.primary : p.s.onSurface,
                        ),
                        icon: Icon(sections['search']!.$2, size: flat ? 21 : 24),
                        selectedIcon: Icon(_filled['search'], size: flat ? 21 : 24),
                      ),
                    ),
                  ),
                ],
              ]),
            ),
          ),
        );
      });
}

/// Gone at once, with Undo.
void removeFeed(BuildContext context, int i) {
  final before = app.settings.tabs;
  app.settings.tabs = [...before]..removeAt(i);
  toast(context, tr('Feed removed'), undo: () => app.settings.tabs = before);
}

void forgetSearch(BuildContext context, int i) {
  final before = app.settings.saved;
  app.settings.saved = [...before]..removeAt(i);
  toast(context, tr('Search deleted'), undo: () => app.settings.saved = before);
}
