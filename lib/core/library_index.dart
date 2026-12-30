import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'library_item.dart';
import 'library_scan.dart';
import 'local_pages.dart';

/// What the last scans read, kept in the cache so the next start shows the library at once and
/// reads only what changed since. The folder is what counts: without the index, or with one that's
/// damaged or another version's, everything is read again and it's made anew.
class LibraryIndex {
  final String path;
  LibraryIndex(this.path);

  Future<void> _last = Future.value();

  /// Completes once everything asked so far is written.
  Future<void> get idle => _last;

  // One at a time, in the order asked.
  Future<T?> _turn<T>(Future<T> Function() f) {
    final run = _last.then<T?>((_) => f()).catchError((Object e) {
      debugPrint('Library index: $e');
      return null;
    });
    _last = run;
    return run;
  }

  /// The items it holds in [roots]; a root that isn't there now (a drive taken out) has none.
  Future<List<LibraryItem>> load(List<String> roots) async => await _turn(() => _loadAway(path, roots)) ?? const [];

  // What was read in folders Hon only reads. The rest of a title is in hon.db.

  /// Each folder's digest the last time, and the places of the titles in it.
  Future<Map<String, (String, List<String>)>> linkedDirs(int folder) async => await _turn(() => _dirsAway(path, folder)) ?? const {};
  Future<List<LinkedPart>> linkedParts(String key) async => await _turn(() => _partsAway(path, key)) ?? const [];

  Future<void> saveLinked(int folder, {Map<String, (String, List<String>)> dirs = const {}, Map<String, List<LinkedPart>> parts = const {}, Iterable<String> gone = const []}) async {
    if (dirs.isNotEmpty || parts.isNotEmpty || gone.isNotEmpty) await _turn(() => _saveLinkedAway(path, folder, dirs, parts, [...gone]));
  }

  /// Everything of [folder], whose titles are [keys].
  Future<void> dropLinked(int folder, Iterable<String> keys) => _turn(() => _dropLinkedAway(path, folder, [...keys]));

  Future<void> save(List<Fact> read, Set<String> lost) async {
    if (read.isNotEmpty || lost.isNotEmpty) await _turn(() => _saveAway(path, read, lost));
  }
}

/// A chapter of a title in a folder Hon only reads, or the title itself, as its file says.
class LinkedPart {
  final String name;

  /// From the folder on.
  final String path;
  final bool folder;
  final int pages;

  /// What the file looked like when it was read; empty when only its name is known.
  final String stamp;

  /// What it says of itself, as a chapter's JSON; empty when it says nothing.
  final String about;
  const LinkedPart(this.name, this.path, {required this.folder, this.pages = 0, this.stamp = '', this.about = ''});
}

// Top level, so the closures sent to the isolate capture nothing else.
Future<Map<String, (String, List<String>)>> _dirsAway(String path, int folder) => Isolate.run(() => _with(path, (db) => {
      for (final r in db.select('SELECT dir, digest, places FROM linked_dirs WHERE folder = ?', [folder]))
        r['dir'] as String: (r['digest'] as String, [for (final x in jsonDecode(r['places'] as String) as List) '$x']),
    }));

Future<List<LinkedPart>> _partsAway(String path, String key) => Isolate.run(() => _with(path, (db) => [
      for (final r in db.select('SELECT name, path, folder, pages, stamp, about FROM linked_parts WHERE key = ? ORDER BY pos', [key]))
        LinkedPart(r['name'] as String, r['path'] as String, folder: r['folder'] != 0, pages: r['pages'] as int, stamp: r['stamp'] as String, about: r['about'] as String),
    ]));

Future<void> _saveLinkedAway(String path, int folder, Map<String, (String, List<String>)> dirs, Map<String, List<LinkedPart>> parts, List<String> gone) =>
    Isolate.run(() => _with(path, (db) {
          db.execute('BEGIN IMMEDIATE');
          final dir = db.prepare('INSERT OR REPLACE INTO linked_dirs (folder, dir, digest, places) VALUES (?, ?, ?, ?)');
          final drop = db.prepare('DELETE FROM linked_parts WHERE key = ?');
          final put = db.prepare('INSERT OR REPLACE INTO linked_parts (key, pos, name, path, folder, pages, stamp, about) VALUES (?, ?, ?, ?, ?, ?, ?, ?)');
          for (final MapEntry(:key, :value) in dirs.entries) {
            dir.execute([folder, key, value.$1, jsonEncode(value.$2)]);
          }
          for (final key in gone) {
            drop.execute([key]);
          }
          for (final MapEntry(:key, :value) in parts.entries) {
            drop.execute([key]);
            for (final (i, x) in value.indexed) {
              put.execute([key, i, x.name, x.path, x.folder ? 1 : 0, x.pages, x.stamp, x.about]);
            }
          }
          for (final st in [dir, drop, put]) {
            st.close();
          }
          db.execute('COMMIT');
        }));

Future<void> _dropLinkedAway(String path, int folder, List<String> keys) => Isolate.run(() => _with(path, (db) {
      db
        ..execute('BEGIN IMMEDIATE')
        ..execute('DELETE FROM linked_dirs WHERE folder = ?', [folder]);
      final drop = db.prepare('DELETE FROM linked_parts WHERE key = ?');
      for (final key in keys) {
        drop.execute([key]);
      }
      drop.close();
      db.execute('COMMIT');
    }));

Future<List<LibraryItem>> _loadAway(String path, List<String> roots) => Isolate.run(() => _with(path, (db) => _load(db, roots)));
Future<void> _saveAway(String path, List<Fact> read, Set<String> lost) => Isolate.run(() => _with(path, (db) => _save(db, read, lost)));

const _version = 1;

T _with<T>(String path, T Function(Database) f) {
  try {
    return _open(path, f);
  } catch (e) {
    // Only a file that's damaged or holds something else goes, never one that's in use or can't be read now.
    if (e is FileSystemException || e is SqliteException && !const {SqlError.SQLITE_CORRUPT, SqlError.SQLITE_NOTADB}.contains(e.resultCode)) rethrow;
    for (final end in ['', '-journal']) {
      final file = File('$path$end');
      if (file.existsSync()) file.deleteSync();
    }
    return _open(path, f);
  }
}

T _open<T>(String path, T Function(Database) f) {
  Directory(p.dirname(path)).createSync(recursive: true);
  final db = sqlite3.open(path);
  try {
    db.execute('PRAGMA busy_timeout = 2000');
    final v = db.select('PRAGMA user_version').first.values.first as int;
    if (v != _version) {
      db
        ..execute('BEGIN IMMEDIATE')
        ..execute('DROP TABLE IF EXISTS facts')
        ..execute('''CREATE TABLE facts (path TEXT PRIMARY KEY, series TEXT NOT NULL, kind TEXT NOT NULL, stamp TEXT NOT NULL,
            added INTEGER NOT NULL, pages INTEGER NOT NULL, info TEXT, art TEXT, first TEXT)''')
        ..execute('PRAGMA user_version = $_version')
        ..execute('COMMIT');
    }
    db
      ..execute('CREATE TABLE IF NOT EXISTS linked_dirs (folder INTEGER NOT NULL, dir TEXT NOT NULL, digest TEXT NOT NULL, places TEXT NOT NULL, PRIMARY KEY (folder, dir)) WITHOUT ROWID')
      ..execute('''CREATE TABLE IF NOT EXISTS linked_parts (key TEXT NOT NULL, pos INTEGER NOT NULL, name TEXT NOT NULL, path TEXT NOT NULL,
          folder INTEGER NOT NULL, pages INTEGER NOT NULL, stamp TEXT NOT NULL, about TEXT NOT NULL, PRIMARY KEY (key, pos)) WITHOUT ROWID''');
    return f(db);
  } finally {
    db.close();
  }
}

List<LibraryItem> _load(Database db, List<String> roots) {
  final here = [for (final r in roots) if (Directory(r).existsSync()) r];
  final titles = <(Fact, String)>[], chapters = <String, List<LibraryItem>>{};
  final elsewhere = <String>{};
  for (final row in db.select('SELECT path, series, kind, stamp, added, pages, info, art, first FROM facts')) {
    final path = row['path'] as String;
    final root = here.where((r) => p.isWithin(r, path)).firstOrNull;
    if (root == null) {
      // Not one of the library's folders any more.
      if (!roots.any((r) => p.isWithin(r, path))) elsewhere.add(path);
      continue;
    }
    final f = Fact(path, FactKind.values.byName(row['kind'] as String),
        series: row['series'] as String,
        stamp: row['stamp'] as String,
        added: DateTime.fromMicrosecondsSinceEpoch(row['added'] as int),
        pages: row['pages'] as int,
        info: row['info'] as String?,
        art: row['art'] as String?,
        first: _first(path, row['first'] as String?));
    if (f.series.isEmpty) {
      titles.add((f, root));
    } else {
      (chapters[f.series] ??= []).add(itemOf(f, root));
    }
  }
  if (elsewhere.isNotEmpty) _save(db, const [], elsewhere);
  return [
    for (final (f, root) in titles)
      if (f.kind != FactKind.series)
        itemOf(f, root)
      else if (chapters[f.path] case final all?)
        seriesOf(f, all),
  ];
}

void _save(Database db, List<Fact> read, Set<String> lost) {
  db.execute('BEGIN IMMEDIATE');
  final drop = db.prepare('DELETE FROM facts WHERE path = ?');
  final put = db.prepare('INSERT OR REPLACE INTO facts (path, series, kind, stamp, added, pages, info, art, first) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)');
  for (final path in lost) {
    drop.execute([path]);
  }
  for (final f in read) {
    put.execute([
      f.path, f.series, f.kind.name, f.settled ? f.stamp : '', f.added.microsecondsSinceEpoch, f.pages, f.info, f.art, //
      if (f.first case final z?) jsonEncode([z.name, z.header, z.packed, z.size, z.method, z.flags, z.modified]) else null,
    ]);
  }
  drop.close();
  put.close();
  db.execute('COMMIT');
}

ZipPage? _first(String archive, String? json) {
  if (json == null) return null;
  final [name as String, header as int, packed as int, size as int, method as int, flags as int, modified as int] = jsonDecode(json) as List;
  return ZipPage(archive, name, header: header, packed: packed, size: size, method: method, flags: flags, modified: modified);
}
