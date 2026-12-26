import 'dart:convert';
import 'dart:io' show gzip;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:sqlite3/sqlite3.dart';

import 'history.dart';
import 'hon_db.dart';
import 'models.dart';
import 'shelf.dart';

/// An undone import, which can be brought back.
typedef UndoneImport = ({String key, DateTime at, int titles});

/// Undone imports kept, the oldest going first.
const _most = 5;

/// What undoing an import takes out, noted in the same transaction: a part with the titles, and
/// one with what was read, which clearing the history deletes.
class UndoneWriter {
  UndoneWriter(this.db, this.series, List<String> records)
      : _readings = _readingsIn(db, series),
        _chapters = {for (final s in series) s: readChapters(db, s)},
        _details = _detailsIn(db, series),
        _records = {for (final k in records) k: ?readMeta(db, k)};
  final Database db;
  final Set<String> series;
  final Map<(String, String), List<Object?>> _readings;
  final Map<String, List<Chapter>> _chapters;
  final Map<String, String> _details;
  final Map<String, String> _records;

  /// To be asked for before [gone] are deleted.
  List<Map<String, dynamic>> titles(List<String> gone) => [for (final e in readTitles(db, gone)) e.toJson()];

  /// After the undo. [from]: the imported title each one was. [categories]: the library's, of which
  /// those [made] by the import or used by [titles] are kept.
  void write({
    required DateTime at,
    required List<Map<String, dynamic>> titles,
    required Map<String, String> from,
    required List<Map<String, dynamic>> categories,
    required Iterable<String> made,
  }) {
    final now = _readingsIn(db, series);
    final readings = [for (final MapEntry(:key, :value) in _readings.entries) if (!listEquals(now[key], value)) [value, now[key]]];
    final chapters = <String, List<Map<String, dynamic>>>{};
    for (final s in series) {
      final left = {for (final c in readChapters(db, s)) c.id};
      final gone = [for (final c in _chapters[s]!) if (!left.contains(c.id)) c.toJson()];
      if (gone.isNotEmpty) chapters[s] = gone;
    }
    if (titles.isEmpty && readings.isEmpty && chapters.isEmpty) return;
    final used = {...made, for (final t in titles) ...(t['categories'] as List? ?? const []).cast<String>()};
    final key = '$undoneRecord${'${at.microsecondsSinceEpoch}'.padLeft(20, '0')}/${titles.length}';
    void put(String part, Object? value) =>
        db.execute('INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)', ['$key/$part', gzip.encode(utf8.encode(jsonEncode(value)))]);
    put('titles', {
      'titles': titles,
      'from': from,
      'chapters': chapters,
      'categories': [for (final c in categories) if (used.contains(c['id'])) c],
    });
    put('read', {'readings': readings, 'details': _details, 'records': _records});
    for (final r in db.select("SELECT key FROM meta WHERE key LIKE '$undoneRecord%/titles' ORDER BY key DESC LIMIT -1 OFFSET $_most").toList()) {
      _drop(db, (r.columnAt(0) as String).replaceFirst(RegExp(r'/titles$'), ''));
    }
  }
}

const _reading = 'series, chapter, page, at, pages, title, number, posted, gallery, marked, hidden, read, spot';

Map<(String, String), List<Object?>> _readingsIn(Database db, Set<String> series) {
  final of = db.prepare('SELECT $_reading FROM history WHERE series = ?');
  try {
    return {for (final s in series) for (final r in of.select([s])) (s, r['chapter'] as String): [...r.values]};
  } finally {
    of.close();
  }
}

Map<String, String> _detailsIn(Database db, Set<String> series) {
  final of = db.prepare('SELECT details FROM series WHERE key = ?');
  try {
    return {for (final s in series) for (final r in of.select([s])) s: r.columnAt(0) as String};
  } finally {
    of.close();
  }
}

void _drop(Database db, String key) => db.execute("DELETE FROM meta WHERE key IN (?, ?)", ['$key/titles', '$key/read']);

/// Newest first.
List<UndoneImport> undoneImports(Database db, Object? _) => [
      for (final r in db.select("SELECT key FROM meta WHERE key LIKE '$undoneRecord%/titles' ORDER BY key DESC"))
        if ((r.columnAt(0) as String).split('/') case [_, final at, final n, _])
          (key: '$undoneRecord$at/$n', at: DateTime.fromMicrosecondsSinceEpoch(int.parse(at)), titles: int.parse(n)),
    ];

Map? _part(Database db, String key, String part) {
  final r = db.select('SELECT value FROM meta WHERE key = ?', ['$key/$part']).firstOrNull;
  return r == null ? null : jsonDecode(utf8.decode(gzip.decode(r.columnAt(0) as List<int>))) as Map;
}

/// What the library has to make room for first.
typedef UndoneNeeds = ({List<String> titles, Map<String, String> from, List<ShelfCategory> categories, List<String> series});

UndoneNeeds? undoneNeeds(Database db, String key) {
  final t = _part(db, key, 'titles');
  if (t == null) return null;
  final titles = [for (final e in t['titles'] as List) ?ShelfEntry.fromJson(e)?.key];
  final read = _part(db, key, 'read');
  return (
    titles: titles,
    from: (t['from'] as Map).cast<String, String>(),
    categories: [for (final c in t['categories'] as List) ?ShelfCategory.fromJson(c)],
    series: {...titles, ...(t['chapters'] as Map).keys.cast<String>(), for (final p in read?['readings'] as List? ?? const []) ((p as List)[0] as List)[0] as String}.toList(),
  );
}

/// Puts back what an undo took out. It only adds: a title in [there] (by its key when it went)
/// stays as it is, and what was read since is joined. [categories]: where a kept one goes, by id.
(List<ShelfEntry>, List<String>) bringUndoneBack(Database db, ({String key, Set<String> there, Map<String, String> categories}) a) {
  final t = _part(db, a.key, 'titles');
  if (t == null) return (const [], const []);
  final added = <ShelfEntry>[], longer = <String>[];
  final chapters = (t['chapters'] as Map).cast<String, List>(), all = <String>{};
  List<Chapter> kept(String s) => [for (final c in chapters[s] ?? const []) ?Chapter.fromJson(c)];
  for (final j in t['titles'] as List) {
    final e = ShelfEntry.fromJson(j);
    if (e == null || !all.add(e.key) || a.there.contains(e.key)) continue;
    e.categories = {for (final c in e.categories) ?a.categories[c]}.toList();
    runOps(db, [insertTitle(e), ...chapterOps(e.key, kept(e.key))]);
    added.add(e);
  }
  // Titles that were in the library before the import, and got chapters from it.
  for (final s in chapters.keys) {
    if (all.contains(s) || readTitles(db, [s]).isEmpty) continue;
    final old = readChapters(db, s), known = {for (final c in old) c.id};
    final more = [for (final c in kept(s)) if (!known.contains(c.id)) c];
    if (more.isEmpty) continue;
    runOps(db, chapterOps(s, [...old, ...more]));
    longer.add(s);
  }
  if (_part(db, a.key, 'read') case final r?) {
    final w = ReadingWriter(db);
    try {
      for (final p in r['readings'] as List) {
        final [was, left] = p as List;
        w.bringBack((was as List).cast<Object?>(), (left as List?)?.cast<Object?>());
      }
    } finally {
      w.close();
    }
    for (final MapEntry(:key, :value) in (r['details'] as Map).entries) {
      db.execute('INSERT INTO series (key, details) SELECT ?, ? WHERE EXISTS (SELECT 1 FROM history WHERE series = ?) ON CONFLICT (key) DO NOTHING', [key, value, key]);
    }
    for (final MapEntry(:key, :value) in (r['records'] as Map).entries) {
      db.execute('INSERT OR IGNORE INTO meta (key, value) VALUES (?, ?)', [key, value]);
    }
  }
  _drop(db, a.key);
  return (added, longer);
}
