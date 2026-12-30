import 'dart:async';

import 'package:flutter/foundation.dart';

import 'change.dart';
import 'chapter_lists.dart';
import 'history.dart';
import 'library.dart';
import 'library_rows.dart';
import 'models.dart';
import 'settings.dart';
import 'shelf.dart';
import 'summaries.dart';

/// Where a title goes on: the chapter's name ('' for a gallery without chapters), the page, from
/// 0, and how many it has (0 when not known).
typedef GoesOn = ({String chapter, int page, int pages});

/// The titles being read, and where each goes on. Its parts are series keys: told when a title's
/// chapters are in and [goesOn] knows better.
class ReadingNow extends ChangeNotifier with Store {
  ReadingNow(this.shelf, this.library, this.history, this.chapters, this.summaries, this.settings);

  final Shelf shelf;
  final Library library;
  final History history;
  final ChapterLists chapters;
  final Summaries summaries;
  final Settings settings;

  static const most = 10;

  // Kept until something is read or counted: a page builds with every key typed.
  final _picked = Expando<(Object, List<LibraryRow>)>();

  /// Of [rows], those started and not read to their end, the one read last first.
  List<LibraryRow> of(List<LibraryRow> rows) {
    final now = _state;
    if (_picked[rows] case (final at, final picked) when at == now) return picked;
    final picked = _pick(rows);
    _picked[rows] = (_state, picked);
    return picked;
  }

  Object get _state => (history.generation, summaries.generation, settings.versionOf(_store));

  /// Titles the user took off, and when each was read last then (µs since epoch).
  static const _store = 'library.notReading';
  Map<String, int> get _leftOut => {
        if (settings.raw(_store) case final Map m)
          for (final MapEntry(:key, :value) in m.entries)
            if (key is String && value is int) key: value,
      };

  void _keepOut(Map<String, int> out) => settings.set(_store, out.isEmpty ? null : out);

  /// Takes [key]'s title off until it's read on. Its place and history stay.
  void leave(String key) {
    if (history.lastReadIn(key) case final at?) _keepOut({..._leftOut, key: at.microsecondsSinceEpoch});
  }

  /// Undoes [leave].
  void putBack(String key) => _keepOut(_leftOut..remove(key));

  List<LibraryRow> _pick(List<LibraryRow> rows) {
    final left = _leftOut, readOn = <String>[];
    bool out(String key, DateTime at) {
      final was = left[key];
      if (was == null) return false;
      if (at.microsecondsSinceEpoch <= was) return true;
      readOn.add(key);
      return false;
    }

    final started = [
      for (final r in rows)
        if (history.lastReadIn(r.title.key) case final at? when !out(r.title.key, at)) (r, at),
    ]..sort((a, b) => b.$2.compareTo(a.$2));
    // After the page that asked is built.
    if (readOn.isNotEmpty) scheduleMicrotask(() => _keepOut(_leftOut..removeWhere((k, _) => readOn.contains(k))));
    final picked = <LibraryRow>[];
    for (final (r, _) in started) {
      // Without a summary yet it may be finished: it comes in with the summary.
      final s = r.summary;
      if (s == null || s.unread == 0) continue;
      picked.add(r);
      if (picked.length == most) break;
    }
    return picked;
  }

  // By series, with what it was worked out from.
  final _known = <String, (Object, GoesOn?)>{};
  final _asked = <String, Object>{};

  Object _now(LibraryTitle t) =>
      (history.versionOf(t.key), shelf.chaptersVersion(t.key), t.item, settings.versionOf(Settings.chapterPart));

  /// Where [t] goes on. Its chapter list is read from the database first: until it's here, this is
  /// where it was left.
  GoesOn? goesOn(LibraryTitle t) {
    final now = _now(t), known = _known[t.key];
    if (known != null && known.$1 == now) return known.$2;
    if (!t.gallery.isSeries) return _left(t);
    if (_asked[t.key] != now) {
      _asked[t.key] = now;
      unawaited(_find(t, now));
    }
    return known == null ? _left(t) : known.$2;
  }

  /// Where [t] was left.
  GoesOn? _left(LibraryTitle t) {
    final last = history.lastIn(t.key);
    if (last == null) return null;
    if (!t.gallery.isSeries) return (chapter: '', page: last.page, pages: last.pages > 0 ? last.pages : t.gallery.pages);
    if (last.number == null) return null;
    return (chapter: Chapter(id: last.chapter, title: '', number: last.number).label, page: last.page, pages: last.pages);
  }

  Future<void> _find(LibraryTitle t, Object now) async {
    // Nothing can be opened without its source: it still says where it was left.
    var found = _left(t);
    try {
      final g = await shelf.withStoredChapters(t.item?.gallery ?? t.gallery);
      await history.loadSeries(t.key);
      if (chapters.progress(g).at case (:final entry, :final spot)) {
        final h = history.of(entry.gallery);
        found = (chapter: entry.chapter.label, page: spot.page, pages: h != null && h.pages > 0 ? h.pages : entry.gallery.pages);
      }
    } on StateError {
      // hon.db can't be read, which the save banner says.
    }
    if (_asked[t.key] != now) return;
    _asked.remove(t.key);
    _known[t.key] = (now, found);
    // Only titles in the big covers are asked for.
    if (_known.length > 64) _known.remove(_known.keys.first);
    changed([t.key]);
  }
}
