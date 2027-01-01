import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/settings.dart';
import '../core/shelf.dart';

/// Where the user is and what one screen asked of another: the shell's section and the way
/// back, each section's tab, requests (search this, go to the top, refresh) and the bottom
/// bars. One per run; the shell starts it again with [restart], tests get a fresh one.
class Navigation extends ChangeNotifier {
  String current = '';
  final visited = <String>{};
  final keys = {for (final s in allSections) s: GlobalKey<NavigatorState>()};

  /// Newest last.
  final trail = <String>[];

  final bars = BarsState();

  final popups = RootPopups();

  /// What Escape does before it goes back, the newest first: true from one that had something to end.
  final escapes = <bool Function()>[];
  bool escape() => escapes.reversed.any((f) => f());

  /// Bumped when the current section is tapped again; visible lists go to the top.
  final topSignal = ValueNotifier<int>(0);

  /// Bumped by F5; only the visible feed reacts.
  final refreshSignal = ValueNotifier<int>(0);

  final libraryTab = ValueNotifier<String>(Shelf.allId);

  /// An index into the user's feeds, or [sourcesTab].
  final homeTab = ValueNotifier<int>(openOn);
  static const sourcesTab = -1;

  /// Where Browse opens until the user picks a tab: `browse.openOn`.
  static const openOn = -2;

  /// The catalogue's tab [i].
  static int catalogueTab(int i) => -100 - i;

  /// Which of the catalogue's tabs [tab] is, or null when it isn't one.
  static int? catalogueIndex(int tab) => tab <= -100 ? -100 - tab : null;
  final feedsTab = ValueNotifier<int>(0);

  /// `queue` or `saved`. Null until first opened, then the queue if anything is downloading.
  final downloadsView = ValueNotifier<String?>(null);

  /// Set it through `openSettings`.
  final settingsCategory = ValueNotifier<String?>(null);

  /// What the desktop search field holds, so the list can narrow to matching sources.
  final browseTyped = ValueNotifier('');

  /// Words from the sidebar's box for the search the Search section already shows.
  final searchWords = ValueNotifier<String?>(null);

  /// What the Search section shows results for, for the sidebar's box.
  final searched = ValueNotifier('');

  /// Set by the sidebar.
  final searchRequest = ValueNotifier<FeedTab?>(null);
  final searchFocusRequest = ValueNotifier<int>(0);

  /// True from a tap that opens a reader until its screen is up, so a second tap meanwhile does
  /// nothing.
  final readerOpening = ValueNotifier(false);

  /// The first section, nothing to go back to, the bars shown, and Library on the category the
  /// user left it on unless they want All every time.
  void restart() {
    current = app.settings.nav.first;
    visited
      ..clear()
      ..add(current);
    trail.clear();
    bars.value = true;
    libraryTab.removeListener(_keepTab);
    libraryTab.value = app.settings.s('lib.openOn') == 'last' ? app.settings.libraryTab ?? Shelf.allId : Shelf.allId;
    libraryTab.addListener(_keepTab);
  }

  void _keepTab() => app.settings.libraryTab = libraryTab.value == Shelf.allId ? null : libraryTab.value;

  void go(String n, {bool back = false}) {
    bars.value = true;
    if (current == n) {
      final st = keys[n]!.currentState;
      if (st != null && st.canPop()) {
        st.popUntil((r) => r.isFirst);
      } else {
        topSignal.value++;
      }
    } else if (!back) {
      trail
        ..remove(n)
        ..add(current);
    }
    current = n;
    visited.add(n);
    notifyListeners();
  }

  void back() => keys[current]?.currentState?.maybePop();

  /// Safe to call during build; it waits a frame.
  void showBars() {
    if (bars.value) return;
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) => bars.value = true);
    } else {
      bars.value = true;
    }
  }
}

/// Replaced only by tests, one per test.
Navigation nav = Navigation();

/// How far the bottom bars have folded away on touch, 0 to 1. Scrolling drags them; setting
/// [value] slides them all the way.
class BarsState extends ChangeNotifier {
  double _hidden = 0;
  double get hidden => _hidden;

  /// Animating under a moving finger draws frames between touch events and the list stutters.
  bool animated = true;

  /// What the bottom bar gave its place to. Scrolling leaves the bars as they are meanwhile.
  final lent = ValueNotifier<Widget?>(null);
  Object? _to;

  void lend(Object to, Widget shown) {
    value = true;
    _to = to;
    lent.value = shown;
  }

  /// Safe to call during build; it waits a frame.
  void release(Object from) {
    if (_to != from) return;
    _to = null;
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _to == null ? lent.value = null : null);
    } else {
      lent.value = null;
    }
  }

  /// True only when the bars are fully shown.
  bool get value => _hidden == 0;
  set value(bool shown) => _set(shown ? 0 : 1, true);

  void follow(double hidden) => _set(hidden, false);

  void _set(double h, bool animate) {
    h = h.clamp(0.0, 1.0);
    if (h == _hidden) return;
    _hidden = h;
    animated = animate;
    notifyListeners();
  }
}

/// Counts the menus, sheets and dialogs open on the root navigator, which a section's own
/// navigator can't see.
class RootPopups extends NavigatorObserver {
  final _open = <Route<dynamic>>{};
  final count = ValueNotifier(0);

  void _set(Route<dynamic>? r, bool on) {
    if (r is! PopupRoute) return;
    on ? _open.add(r) : _open.remove(r);
    // Routes of a disposed navigator go without a didPop.
    _open.removeWhere((x) => !x.isActive);
    count.value = _open.length;
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => _set(route, true);
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => _set(route, false);
  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) => _set(route, false);
  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    _set(oldRoute, false);
    _set(newRoute, true);
  }
}
