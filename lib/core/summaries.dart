import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:sqlite3/sqlite3.dart';

import 'change.dart';
import 'chapter_filter.dart';
import 'db.dart';
import 'history.dart';
import 'hon_db.dart';
import 'library.dart';
import 'models.dart';
import 'settings.dart';
import 'shelf.dart';
import 'telemetry.dart';

/// What the library shows of a series' chapters: how many are unread (null when none are
/// known), how many its site lists, in which languages (lower case), and how far it's read: [done]
/// of the [total] chapters the user reads, or of the pages of a gallery without chapters.
class TitleSummary {
  final int? unread;
  final int chapters;
  final Set<String> languages;
  final int done, total;
  const TitleSummary(this.unread, this.chapters, this.languages, {this.done = 0, this.total = 0});

  /// 0 to 1; 0 while nothing of it is read to its end.
  double get part => total == 0 ? 0 : (done / total).clamp(0.0, 1.0);
}

/// The [TitleSummary] of each title the library shows, downloaded ones outside it too. Chapter
/// lists stay in hon.db, so these are worked out there, by [countUnread], and kept there with what they
/// were worked out from. Asked for one that's out of date, [of] gives the last one and has it worked out again; its parts
/// (series keys) are told when it's in.
class Summaries extends ChangeNotifier with Store {
  Summaries(this.db, this.shelf, this.history, this.settings, this.library);

  final Db db;
  final Shelf shelf;
  final History history;
  final Settings settings;
  final Library library;

  // Bump when what a summary says, or how it's worked out, changes: every stored one is redone.
  static const _algorithm = 2;

  // By series: the summary, and the inputs it was worked out with, or for one read from hon.db
  // (null) what it was worked out with there and whether a write since made it stale.
  final _rows = <String, (TitleSummary, Object?)>{};
  final _stored = <String, (String, bool)>{};

  /// How many summaries were worked out (telemetry reports it with the library's rows).
  int worked = 0;

  /// Moves when a series' languages do.
  int languagesVersion = 0;

  Future<void> load() async {
    try {
      final rows = await db.read(_loadSummaries, null);
      _rows.clear();
      _stored.clear();
      for (final (key, s, inputs, stale) in rows) {
        _rows[key] = (s, null);
        _stored[key] = (inputs, stale);
      }
    } on Object {
      // Worked out again as they're asked for.
    }
  }

  /// How many chapters [seriesKey]'s site lists, as last worked out; null when not known.
  int? chaptersIn(String seriesKey) => _rows[seriesKey]?.$1.chapters;

  /// [t]'s summary, perhaps out of date: then a new one is on its way. Null until there's one.
  TitleSummary? of(LibraryTitle t) {
    final key = t.key, row = _rows[key];
    if (row == null) {
      _ask(t, _now(t));
      return null;
    }
    final now = _now(t);
    if (row.$2 == now) return row.$1;
    if (row.$2 == null) {
      if (_stored[key] case (final inputs, final stale) when !stale && inputs == _inputs(t)) {
        _rows[key] = (row.$1, now);
        return row.$1;
      }
    }
    _ask(t, now);
    return row.$1;
  }

  // What a summary is worked out from, as it is now in this run.
  Object _now(LibraryTitle t) =>
      (history.versionOf(t.key), settings.versionOf(Settings.chapterPart), _linked(t) ? 'linked' : t.item, shelf.chaptersVersion(t.key));

  // The same for hon.db's rows, apart from the history and chapter lists it holds itself.
  String _inputs(LibraryTitle t) {
    final saved = _linked(t) ? ['linked'] : [for (final c in t.item?.chapters ?? const <LibraryItem>[]) '${c.gallery.chapter}:${c.gallery.pages}']..sort();
    final single = t.gallery.isSeries ? '' : 'single ${t.gallery.pages}';
    final text = '$_algorithm\n$single\n${jsonEncode(settings.chapterFilterFor(t.key).toJson())}\n${saved.join('\n')}';
    return md5.convert(utf8.encode(text)).toString();
  }

  /// All its listed chapters are on disk, and only read in when it's opened.
  static bool _linked(LibraryTitle t) => t.item?.linked ?? false;

  final _asked = <String, (_Ask, Object)>{};
  // What couldn't be worked out, not asked again while its inputs stay the same.
  final _failed = <String, Object>{};
  Future<void>? _running;

  /// Done when every summary asked for so far is worked out (or couldn't be).
  @visibleForTesting
  Future<void> settled() async {
    for (var r = _running; r != null; r = _running) {
      await r;
    }
  }

  void _ask(LibraryTitle t, Object now) {
    if (_failed[t.key] == now || _asked[t.key]?.$2 == now) return;
    final item = t.item;
    _asked[t.key] = (
      _Ask(t.key, settings.chapterFilterFor(t.key), [for (final c in item?.chapters ?? const <LibraryItem>[]) c.gallery.asChapter], _inputs(t),
          single: t.gallery.isSeries ? null : t.gallery.pages, linked: _linked(t)),
      now,
    );
    _running ??= Future.microtask(_run);
  }

  static const _slice = 100;

  Future<void> _run() async {
    try {
      while (_asked.isNotEmpty) {
        final batch = _asked.entries.take(_slice).toList();
        for (final e in batch) {
          _asked.remove(e.key);
        }
        Map<String, TitleSummary> done;
        try {
          done = await Telemetry.span('summaries', () => db.change(_summarize, [for (final e in batch) e.value.$1]), {'n': batch.length});
        } on Object {
          for (final e in batch) {
            _failed[e.key] = e.value.$2;
          }
          continue;
        }
        worked += done.length;
        for (final e in batch) {
          if (done[e.key] case final s?) {
            if (!setEquals(_rows[e.key]?.$1.languages ?? const {}, s.languages)) languagesVersion++;
            _rows[e.key] = (s, e.value.$2);
            _stored.remove(e.key);
          }
        }
        changed(done.keys);
      }
    } finally {
      _running = null;
    }
  }
}

class _Ask {
  final String key;
  final ChapterFilter filter;
  final List<Chapter> saved;
  final String inputs;

  /// For a gallery without chapters, its pages: it's one unread, or none.
  final int? single;
  final bool linked;
  const _Ask(this.key, this.filter, this.saved, this.inputs, {this.single, required this.linked});
}

List<(String, TitleSummary, String, bool)> _loadSummaries(Database db, Object? _) => [
      for (final r in db.select('SELECT series, unread, chapters, languages, done, total, inputs, stale FROM summary'))
        (
          r['series'] as String,
          TitleSummary(r['unread'] as int?, r['chapters'] as int, {for (final l in (r['languages'] as String).split('\n')) if (l.isNotEmpty) l},
              done: r['done'] as int, total: r['total'] as int),
          r['inputs'] as String,
          r['stale'] != 0,
        ),
    ];

Map<String, TitleSummary> _summarize(Database db, List<_Ask> asks) {
  final out = <String, TitleSummary>{};
  final read = db.prepare('SELECT chapter, page, pages, at, marked, hidden, read FROM history WHERE series = ?');
  final put = db.prepare('INSERT OR REPLACE INTO summary (series, unread, chapters, languages, done, total, inputs, stale) VALUES (?, ?, ?, ?, ?, ?, ?, 0)');
  try {
    for (final a in asks) {
      final stored = readChapters(db, a.key);
      final listed = stored.isNotEmpty ? stored : a.saved;
      final progress = {
        for (final r in read.select([a.key]))
          r['chapter'] as String: Progress(a.key, r['chapter'] as String, r['page'] as int, DateTime.fromMicrosecondsSinceEpoch(r['at'] as int),
              pages: r['pages'] as int, marked: r['marked'] != 0, hidden: r['hidden'] != 0, read: r['read'] != 0),
      };
      final unread = a.single != null ? (History.isFinished(progress[''], a.single!) ? 0 : 1) : countUnread(listed, a.filter, {for (final c in a.linked ? listed : a.saved) c.id},
          progress.isEmpty ? null : (chapter, pages) => History.isFinished(progress[chapter], pages));
      final languages = {for (final c in stored) if (c.language.isNotEmpty) c.language.toLowerCase()};
      final (done, total) = _howFar(a, listed, progress);
      put.execute([a.key, unread, stored.length, languages.join('\n'), done, total, a.inputs]);
      out[a.key] = TitleSummary(unread, stored.length, languages, done: done, total: total);
    }
  } finally {
    read.close();
    put.close();
  }
  return out;
}

(int, int) _howFar(_Ask a, List<Chapter> listed, Map<String, Progress> progress) {
  if (a.single case final pages?) {
    final h = progress[''], n = h != null && h.pages > 0 ? h.pages : pages;
    return h == null ? (0, n) : (History.isFinished(h, pages) ? n : h.page, n);
  }
  bool read(Chapter c) => History.isFinished(progress[c.id], c.pages);
  final saved = {for (final c in a.linked ? listed : a.saved) c.id};
  // Not the filters on what's read or saved: hiding read chapters doesn't unread them.
  final all = pickChapters(listed, a.filter.copyWith(read: 'all', saved: 'all'), (c) => c, isRead: read, isSaved: (c) => saved.contains(c.id));
  return (all.where(read).length, all.length);
}
