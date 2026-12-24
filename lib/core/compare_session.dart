import 'dart:async';

import 'package:flutter/foundation.dart';

import '../sources/source.dart';
import 'change.dart';
import 'copies.dart';
import 'models.dart';
import 'settings.dart';
import 'versions.dart';
import 'work.dart';

/// Compare sources for one title: its own series page, every other source searched for it by its
/// names ([NameSearch]), its copies grouped on another isolate and compared as they come
/// in. Worked out at most every [batch], never while drawing.
class CompareSession extends ChangeNotifier {
  CompareSession(this.gallery,
      {required this.copies, this.batch = const Duration(milliseconds: 100), bool away = true, this.own = true}) {
    _loader = CopyLoader(copies)..addListener(_changed);
    _groups = CopyGroups(_loader, away: away, changed: _changed);
    _work = Batch(batch, _update);
    _settings = Listenable.merge([for (final k in const ['versions.', Settings.chapterPart, 'browse.languages']) copies.settings.part(k)])
      ..addListener(_changed);
  }

  final Gallery gallery;
  final Copies copies;

  /// Whether [gallery] is a copy on a source. A catalogue title isn't: it only brings the names
  /// its copies are found by, and is never among them.
  final bool own;

  /// How long changes gather before they're worked out ([Batch]).
  final Duration batch;

  late final CopyLoader _loader;
  late final CopyGroups _groups;
  late final Batch _work;
  late final Listenable _settings;
  final _stop = Stop();
  NameSearch? _names;
  Map<String, List<Gallery>>? _results;
  var _searching = true;

  /// The title's own copy, its series page once that's in.
  Gallery get current => _loader.fetched[gallery.key] ?? gallery;

  /// Whether other sources are searched yet: they are once the title's own page is in.
  bool get started => _results != null;

  /// Whether some source is still being searched, or what came in is still being grouped.
  bool get searching => _searching || _groups.busy;

  /// Sources not yet searched.
  int get left => _asked.length - (_results?.length ?? 0);
  List<Source> _asked = const [];

  /// The title's copies, [current] among them; null while no other source has it.
  VersionGroup? group;

  /// [group] compared; null until two of its copies are in.
  Compared? compared;

  /// Completes once nothing more can change [group] or [compared]: every source searched, the
  /// copies grouped, and the group's copies in. Also when it's disposed first.
  Future<void> get done => _done.future;
  final _done = Completer<void>();

  Future<void> start() async {
    _asked = [for (final s in copies.searched) if (s.id != gallery.source) s];
    try {
      final d = own ? await _loader.fetch(gallery, fresh: true) : null;
      _stop.check();
      final names = _names = NameSearch.title(copies, _loader, d ?? gallery, changed: () => _found(_names!));
      _results = {};
      _changed();
      names.askAll(_asked);
      _found(names);
      await names.done;
      _searching = false;
      _changed();
    } on Stopped {
      return;
    }
  }

  void _found(NameSearch names) {
    if (_stop.stopped) return;
    _results = {...names.results};
    _changed();
  }

  void _changed() {
    if (!_stop.stopped) _work.mark();
  }

  void _update() {
    final r = _results;
    if (r != null) {
      final mine = current;
      _groups.update([
        [mine],
        for (final l in r.values) l,
      ], copies.settings.versionsApart, keep: gallery.key);
      final found = _groups.groups.where((g) => g.copies.any((c) => c.key == mine.key)).firstOrNull;
      final others = found == null || own ? found : VersionGroup([for (final c in found.copies) if (c.key != mine.key) c]);
      final gr = others == null || others.copies.isEmpty ? null : others;
      group = gr;
      if (gr != null) _groups.load(gr, fresh: own ? gallery.key : null, stop: _stop);
      compared = gr == null ? null : _loader.compare(gr, partial: true, keep: gallery.key);
    }
    if (!_done.isCompleted && started && !searching && (group == null || _settled(compared))) _done.complete();
    notifyListeners();
  }

  static bool _settled(Compared? c) => c != null && c.waiting.isEmpty && !c.measuring;

  /// Nothing more starts, and nothing is told. Pages already loading finish into [Copies]' cache
  /// for whoever asks next.
  @override
  void dispose() {
    _stop.stop();
    _names?.stop();
    if (!_done.isCompleted) _done.complete();
    _work.close();
    _settings.removeListener(_changed);
    _groups.dispose();
    _loader.dispose();
    super.dispose();
  }
}

/// How far [BetterSources] is with one title.
enum BetterState { waiting, searching, comparing, alone, best, better, moved }

/// A title whose best copy is on another source: its own copy and stats, and the best.
typedef Better = ({Gallery current, (Gallery, VersionStats) best, VersionStats mine});

/// Better sources: each title in turn compared on every source as Compare sources does it
/// ([CompareSession]), so both say the same of it, and its best copy found when that isn't its own.
class BetterSources extends ChangeNotifier with Store {
  BetterSources(this.titles, {required this.copies, this.batch = const Duration(milliseconds: 100), this.away = true});

  final List<Gallery> titles;
  final Copies copies;

  /// [CompareSession.batch].
  final Duration batch;
  final bool away;

  static Object titlePart(String key) => ('title', key);

  /// [checked] changed.
  static const checkedPart = #checked;

  final _state = <String, BetterState>{};
  final _better = <String, Better>{};
  final _stop = Stop();
  CompareSession? _session;
  var _checked = 0;

  BetterState state(String key) {
    read(titlePart(key));
    return _state[key] ?? BetterState.waiting;
  }

  /// What [state] found: set for [BetterState.better] and [BetterState.moved].
  Better? better(String key) {
    read(titlePart(key));
    return _better[key];
  }

  /// The user moved the title [key] to its best copy.
  void moved(String key) {
    if (_state[key] == BetterState.better) _set(key, BetterState.moved);
  }

  /// How many titles are checked.
  int get checked {
    read(checkedPart);
    return _checked;
  }

  Future<void> start() async {
    for (final g in titles) {
      if (_stop.stopped) return;
      _set(g.key, BetterState.searching);
      final s = _session = CompareSession(g, copies: copies, batch: batch, away: away);
      s.addListener(() {
        if (!s.searching && s.group != null && _state[g.key] == BetterState.searching) _set(g.key, BetterState.comparing);
      });
      unawaited(s.start());
      await s.done;
      if (_stop.stopped) return;
      final ranked = s.compared?.ranked ?? const [];
      final best = ranked.firstOrNull;
      final ours = ranked.where((c) => c.$1.key == g.key).firstOrNull;
      _session = null;
      s.dispose();
      if (s.group == null) {
        _set(g.key, BetterState.alone, checked: true);
      } else if (best == null || ours == null || best.$1.key == g.key) {
        _set(g.key, BetterState.best, checked: true);
      } else {
        _better[g.key] = (current: ours.$1, best: best, mine: ours.$2);
        _set(g.key, BetterState.better, checked: true);
      }
    }
  }

  void _set(String key, BetterState state, {bool checked = false}) {
    _state[key] = state;
    if (checked) _checked++;
    changed([titlePart(key), if (checked) checkedPart]);
  }

  /// No other title is checked, and nothing more is told.
  @override
  void dispose() {
    _stop.stop();
    _session?.dispose();
    super.dispose();
  }
}
