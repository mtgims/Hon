import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import 'copies.dart';
import 'models.dart';
import 'settings.dart';
import 'versions.dart';
import 'work.dart';

/// Compare sources for one title: its own series page, every other source searched for it by its
/// names ([Copies.searchOthers]), its copies grouped on another isolate and compared as they come
/// in. Worked out at most every [batch], never while drawing.
class CompareSession extends ChangeNotifier {
  CompareSession(this.gallery, {required this.copies, this.batch = const Duration(milliseconds: 100), bool away = true}) {
    _loader = CopyLoader(copies)..addListener(_changed);
    _grouping = VersionGrouping(away: away, changed: _changed);
    _settings = Listenable.merge([for (final k in const ['versions.', Settings.chapterPart, 'browse.languages']) copies.settings.part(k)])
      ..addListener(_changed);
  }

  final Gallery gallery;
  final Copies copies;

  /// How long changes gather before they're worked out; zero works each out at once. Widget tests
  /// pass zero: their fake clock settles at the first frame with nothing to draw.
  final Duration batch;

  late final CopyLoader _loader;
  late final VersionGrouping _grouping;
  late final Listenable _settings;
  final _stop = Stop();
  final _facts = HashMap<Gallery, CopyFacts>.identity();
  Map<String, List<Gallery>>? _results;
  var _searching = true, _dirty = false, _working = false;
  Timer? _timer;
  List<List<Gallery>>? _sent;
  Set<String> _apart = const {};

  /// The title's own copy, its series page once that's in.
  Gallery get current => _loader.fetched[gallery.key] ?? gallery;

  /// Whether other sources are searched yet: they are once the title's own page is in.
  bool get started => _results != null;

  /// Whether some source is still being searched, or what came in is still being grouped.
  bool get searching => _searching || _grouping.busy;

  /// Sources not yet searched.
  int get left => copies.sources.length - 1 - (_results?.length ?? 0);

  /// The title's copies, [current] among them; null while no other source has it.
  VersionGroup? group;

  /// [group] compared; null until two of its copies are in.
  Compared? compared;

  Future<void> start() async {
    try {
      final d = await _loader.fetch(gallery, fresh: true);
      _stop.check();
      _results = {};
      _changed();
      await copies.searchOthers(d ?? gallery, _loader, stop: _stop, each: (id, l) {
        _results = {...?_results, id: l};
        _changed();
      });
      _searching = false;
      _changed();
    } on Stopped {
      return;
    }
  }

  void _changed() {
    if (_stop.stopped) return;
    _dirty = true;
    if (batch == Duration.zero) return _work();
    _timer ??= Timer(batch, _work);
  }

  void _work() {
    _timer = null;
    // A page already loaded comes back while the copies are compared: once that's done, it goes
    // round again.
    if (_stop.stopped || _working) return;
    _working = true;
    try {
      while (_dirty) {
        _dirty = false;
        _update();
      }
    } finally {
      _working = false;
    }
    notifyListeners();
  }

  void _update() {
    final r = _results;
    if (r == null) return;
    final mine = current;
    final bySource = [
      [mine],
      for (final l in r.values) l,
    ];
    final apart = copies.settings.versionsApart;
    if (!_sameLists(bySource, _sent) || !setEquals(apart, _apart)) {
      _sent = bySource;
      _apart = apart;
      _grouping.update([for (final l in bySource) [for (final g in l) (g, _facts[g] ??= CopyFacts(g))]], apart);
    }
    final gr = _grouping.groups.where((g) => g.copies.any((c) => c.key == mine.key)).firstOrNull;
    group = gr;
    if (gr != null) unawaited(_loader.load(gr, fresh: gallery.key, stop: _stop).catchError((Object _) {}, test: (e) => e is Stopped));
    compared = gr == null ? null : _loader.compare(gr, partial: true);
  }

  static bool _sameLists(List<List<Gallery>> a, List<List<Gallery>>? b) {
    if (b == null || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].length != b[i].length) return false;
      for (var j = 0; j < a[i].length; j++) {
        if (!identical(a[i][j], b[i][j])) return false;
      }
    }
    return true;
  }

  /// Nothing more starts, and nothing is told. Pages already loading finish into [Copies]' cache
  /// for whoever asks next.
  @override
  void dispose() {
    _stop.stop();
    _timer?.cancel();
    _settings.removeListener(_changed);
    _grouping.dispose();
    _loader.dispose();
    super.dispose();
  }
}
