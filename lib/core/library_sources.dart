import 'dart:async';

import 'package:flutter/foundation.dart';

import '../sources/source.dart';
import 'shelf.dart';
import 'work.dart';

enum SourceHealth {
  /// Its extension is no longer installed.
  uninstalled,

  /// Not known, or not yet.
  unknown,
  answers,
  silent,
}

/// The sources the library's titles are from, and whether each still answers: [check] opens a
/// title on each. Those uninstalled come first, then those with most titles.
class LibrarySources extends ChangeNotifier {
  LibrarySources(this.shelf, this.sources);

  final Shelf shelf;
  final Map<String, Source> sources;
  final _stop = Stop();
  final _health = <String, SourceHealth>{};

  /// Titles tried on a source before it's said not to answer: one may be gone from it.
  static const tries = 2;
  static const atOnce = 6;
  static const patience = Duration(seconds: 20);

  /// Errors a site that works gives too.
  static const _working = {'login', 'notFound', 'limit', 'browserCheck'};

  /// Source id → its titles, without the user's own files.
  Map<String, List<ShelfEntry>> get _titles {
    final by = <String, List<ShelfEntry>>{};
    for (final e in shelf.entries.values) {
      if (e.gallery.source != 'local') (by[e.gallery.source] ??= []).add(e);
    }
    return by;
  }

  List<({String id, int titles, SourceHealth health})> get all {
    final l = [
      for (final MapEntry(:key, :value) in _titles.entries)
        (id: key, titles: value.length, health: sources.containsKey(key) ? _health[key] ?? SourceHealth.unknown : SourceHealth.uninstalled),
    ];
    int first(SourceHealth h) => h == SourceHealth.uninstalled ? 0 : 1;
    return l
      ..sort((a, b) => switch (first(a.health) - first(b.health)) {
            0 => a.titles == b.titles ? a.id.compareTo(b.id) : b.titles - a.titles,
            final d => d,
          });
  }

  Future<void> check() async {
    final pool = Pool(atOnce), got = <String, SourceHealth>{};
    try {
      await Future.wait([
        for (final MapEntry(:key, :value) in _titles.entries)
          if (sources[key] case final s?) pool.run(() async => got[key] = await _ask(s, value), stop: _stop),
      ]);
    } on Stopped {
      return;
    }
    // None at all: it's the connection that's down.
    if (got.isEmpty || !got.containsValue(SourceHealth.answers)) return;
    _health.addAll(got);
    notifyListeners();
  }

  Future<SourceHealth> _ask(Source s, List<ShelfEntry> titles) async {
    for (final e in titles.take(tries)) {
      final asking = _stop.child();
      try {
        await _stop.within(s.latest(e.gallery, stop: asking), patience);
        return SourceHealth.answers;
      } on Stopped {
        rethrow;
      } on SourceException catch (e) {
        if (_working.contains(e.code)) return SourceHealth.answers;
      } on Exception {
        asking.stop();
      }
    }
    return SourceHealth.silent;
  }

  @override
  void dispose() {
    _stop.stop();
    super.dispose();
  }
}
