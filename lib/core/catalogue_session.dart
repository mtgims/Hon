import 'dart:async';

import 'package:flutter/foundation.dart';

import 'blacklist.dart';
import 'catalogue.dart';
import 'telemetry.dart';
import 'change.dart';
import 'settings.dart';
import 'work.dart';

/// One view of the catalogue as the user scrolls it: pages asked for one at a time, each title
/// judged by the user's rules once when it comes in, and the list only ever growing, so a page
/// coming in tells [countPart] once and the titles already shown stay as they are. Only the rules
/// changing rebuilds it all.
class CatalogueSession extends ChangeNotifier with Store {
  CatalogueSession(this.catalogue, this.query, {required this.settings, this.lookups = 4}) {
    _rules = Listenable.merge([for (final k in const ['rules', 'disabledLists', 'bl.']) settings.part(k)])..addListener(_refilter);
  }

  final Catalogue catalogue;
  final CatalogueQuery query;
  final Settings settings;

  /// MangaUpdates ids looked up in the catalogue at once, for Latest updates.
  final int lookups;

  /// How many titles are shown changed.
  static const countPart = #count;

  /// [state] changed.
  static const statePart = #state;

  late final Listenable _rules;
  final _stop = Stop();
  final _all = <CatalogueTitle>[];
  final _shown = <CatalogueTitle>[];
  final _verdicts = <int, BlAction>{};
  final _ids = <int>{};
  var _page = 0, _more = true, _loading = false, _limited = false, _hidden = 0;
  Object? _error;

  // Latest updates: the releases page being worked through.
  var _releasePage = 0, _lastReleases = false;
  var _pending = <String>[];
  final _muSeen = <String>{};

  /// Titles shown; the first [count] of them never change until the rules do.
  int get count {
    read(countPart);
    return _shown.length;
  }

  CatalogueTitle at(int i) => _shown[i];

  /// Blur or dim for [t], when a rule says so.
  BlAction? verdictOf(CatalogueTitle t) => _verdicts[t.id];

  /// Whether a page is on its way.
  bool get loading {
    read(statePart);
    return _loading;
  }

  /// Why the last page failed; null once another is asked for.
  Object? get error {
    read(statePart);
    return _error;
  }

  /// Whether nothing more comes.
  bool get end {
    read(statePart);
    return !_more;
  }

  /// Whether more exist past how far the catalogue lets a view go.
  bool get limited {
    read(statePart);
    return _limited;
  }

  /// Titles the user's rules hide.
  int get hidden {
    read(statePart);
    return _hidden;
  }

  /// The next page, unless one is on its way or nothing more comes. Latest updates go on through
  /// release pages until one adds a title, a few at most.
  Future<void> more() async {
    if (_loading || !_more || _stop.stopped) return;
    _loading = true;
    _error = null;
    changed(const [statePart]);
    try {
      if (query.sort == CatalogueSort.latestUpdates) {
        for (var tries = 0; tries < 4 && _more; tries++) {
          if (await _nextReleases() > 0) break;
        }
      } else {
        await _nextPage();
      }
    } on Stopped {
      return;
    } catch (e) {
      _error = e;
    }
    _loading = false;
    changed(const [countPart, statePart]);
  }

  /// After an error: the page that failed, again.
  Future<void> retry() => more();

  Future<void> _nextPage() async {
    final page = _page + 1;
    final got = await catalogue.page(query, page, stop: _stop);
    _stop.check();
    _page = page;
    _add(got.items);
    final reach = page * MangaBaka.pageSize >= catalogue.depth;
    _limited = got.more && reach;
    _more = got.more && !reach && got.items.isNotEmpty;
  }

  /// Adds the next titles from MangaUpdates' releases, each once, a few looked up at a time.
  /// Returns how many it showed.
  Future<int> _nextReleases() async {
    if (_pending.isEmpty) {
      final page = _releasePage + 1;
      final got = await catalogue.releases(page, stop: _stop);
      _stop.check();
      _releasePage = page;
      _pending = [for (final id in got.ids) if (_muSeen.add(id)) id];
      _lastReleases = !got.more;
      if (_pending.isEmpty) {
        _more = !_lastReleases;
        return 0;
      }
    }
    final take = _pending.take(25).toList();
    _pending = _pending.skip(take.length).toList();
    final pool = Pool(lookups);
    final found = await Future.wait([
      for (final id in take)
        pool.run(() => catalogue.byMangaUpdates(id, stop: _stop).then<CatalogueTitle?>((t) => t, onError: (Object e) {
              if (e is Stopped) throw e;
              return null;
            }), stop: _stop),
    ]);
    _stop.check();
    final before = _shown.length;
    _add([for (final t in found) if (t != null && query.accepts(t)) t]);
    _more = !(_lastReleases && _pending.isEmpty);
    return _shown.length - before;
  }

  void _add(List<CatalogueTitle> items) => Telemetry.time('catalogue.add', () {
        for (final t in items) {
          if (!_ids.add(t.id)) continue;
          _all.add(t);
          _judge(t);
        }
      }, () => {'n': items.length});

  void _judge(CatalogueTitle t) {
    final v = settings.verdict(t.gallery, 'browse').action;
    if (v == BlAction.hide) {
      _hidden++;
      return;
    }
    if (v != null) _verdicts[t.id] = v;
    _shown.add(t);
  }

  /// Moves each time the rules change what's shown, so the titles drawn are made again.
  int get refiltered => _refiltered;
  var _refiltered = 0;

  void _refilter() {
    _refiltered++;
    _shown.clear();
    _verdicts.clear();
    _hidden = 0;
    for (final t in _all) {
      _judge(t);
    }
    changedAll();
  }

  @override
  void dispose() {
    _stop.stop();
    _rules.removeListener(_refilter);
    super.dispose();
  }
}
