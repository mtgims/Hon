import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import 'db.dart';
import 'models.dart';

/// The tables of hon.db.
///
/// History: `series` holds each series' details once (what the first entry of a series carries
/// in history.json), `history` a row per reading; a reading of a gallery that isn't a chapter
/// keeps its whole gallery in `gallery`. `at` is microseconds since the epoch. `spot` is how far
/// down the page it was left ([Spot.within]); null for the page as a whole.
///
/// The library: `titles` a row per title, in the order they were added (rowid), with its details
/// as JSON; `chapters` each series' list as its site last gave it, in order; `updates` the
/// chapters checks found, oldest first; `meta` 'library' the categories and the rest of
/// library.json's top level.
///
/// `summary` is what the library shows of each title's chapters, worked out from the others:
/// `stale` is set by every write to that series' history or chapters, `inputs` names what it was
/// worked out with that isn't in this file (the chapter filter, chapters saved on disk). `done` of
/// `total` is how far the title is read.
///
/// Folders whose titles are read where they are, never written to: `linked_folders`, and in
/// `linked_titles` a row per title found, by its `place` in the folder. `path` is where it is and
/// `first` its first chapter, both from the folder on; `print` tells it again when it was moved;
/// `art` is a cover of its own, `told` is 0 while its chapters' own ids weren't read. One that isn't in `titles` was taken out by the user.
///
/// `meta` also notes the history.json and library.json last brought in, what each import from
/// another app did ([importRecord]), what undoing one took out ([undoneRecord]) and libraries an
/// import replaced (both gzipped).
const honSchema = Schema(5, [
  'CREATE TABLE series (key TEXT PRIMARY KEY, details TEXT NOT NULL) WITHOUT ROWID',
  '''CREATE TABLE history (
    series TEXT NOT NULL, chapter TEXT NOT NULL, page INTEGER NOT NULL, at INTEGER NOT NULL,
    pages INTEGER NOT NULL DEFAULT 0, title TEXT NOT NULL DEFAULT '', number REAL, posted TEXT, gallery TEXT,
    marked INTEGER NOT NULL DEFAULT 0, hidden INTEGER NOT NULL DEFAULT 0, read INTEGER NOT NULL DEFAULT 0,
    spot REAL, PRIMARY KEY (series, chapter)) WITHOUT ROWID''',
  'CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT) WITHOUT ROWID',
  ..._library,
  ..._howFar,
  ..._linked,
], upgrade: {
  1: _library,
  2: ['ALTER TABLE history ADD COLUMN spot REAL'],
  3: _howFar,
  4: _linked,
});

const _linked = [
  "CREATE TABLE linked_folders (id INTEGER PRIMARY KEY, path TEXT NOT NULL UNIQUE, categories TEXT NOT NULL DEFAULT '')",
  '''CREATE TABLE linked_titles (folder INTEGER NOT NULL, place TEXT NOT NULL, key TEXT NOT NULL, kind TEXT NOT NULL,
    path TEXT NOT NULL, first TEXT NOT NULL, print TEXT NOT NULL DEFAULT '', art TEXT NOT NULL DEFAULT '', added INTEGER NOT NULL,
    told INTEGER NOT NULL DEFAULT 1, lost INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (folder, place)) WITHOUT ROWID''',
];

const _howFar = [
  'ALTER TABLE summary ADD COLUMN done INTEGER NOT NULL DEFAULT 0',
  'ALTER TABLE summary ADD COLUMN total INTEGER NOT NULL DEFAULT 0',
];

const _library = [
  '''CREATE TABLE titles (key TEXT NOT NULL UNIQUE, added INTEGER NOT NULL, categories TEXT NOT NULL DEFAULT '',
    checked INTEGER, details TEXT NOT NULL)''',
  '''CREATE TABLE chapters (
    series TEXT NOT NULL, pos INTEGER NOT NULL, id TEXT NOT NULL, title TEXT NOT NULL DEFAULT '', number REAL,
    posted TEXT, pages INTEGER NOT NULL DEFAULT 0, language TEXT NOT NULL DEFAULT '', groups TEXT,
    PRIMARY KEY (series, pos)) WITHOUT ROWID''',
  'CREATE TABLE updates (series TEXT NOT NULL, chapter TEXT NOT NULL, at INTEGER NOT NULL)',
  '''CREATE TABLE summary (series TEXT PRIMARY KEY, unread INTEGER, chapters INTEGER NOT NULL DEFAULT 0,
    languages TEXT NOT NULL DEFAULT '', inputs TEXT NOT NULL DEFAULT '', stale INTEGER NOT NULL DEFAULT 1) WITHOUT ROWID''',
];

/// For writes that change what a series' summary is worked out from.
const staleSeries = 'UPDATE summary SET stale = 1 WHERE series = ?';
const staleAll = 'UPDATE summary SET stale = 1';

/// Where `meta` keeps what an import did, for its undo.
const importRecord = 'mihon.import/';

/// And where the titles it brought in went since, for the same undo.
const movedRecord = 'mihon.moved/';

/// What undoing an import took out, to bring it back: `<time>/<titles>/titles` and `…/read`.
const undoneRecord = 'mihon.undone/';

/// Written when the history is cleared: `sync.dart` hears of it by this.
const clearedMark = 'history.cleared';

/// Clearing the history clears what was read in those too.
const forgetUndone = "DELETE FROM meta WHERE key LIKE '$undoneRecord%/read' OR key LIKE '$undoneRecord%/0/titles'";

/// Clearing the history clears what imports note of it too.
const forgetImported = "UPDATE meta SET value = json_set(value, '\$.readings', json('{}'), '\$.hid', json('{}')) WHERE key LIKE '$importRecord%' OR key LIKE '$movedRecord%'";

String? readMeta(Database db, String key) {
  final r = db.select('SELECT value FROM meta WHERE key = ?', [key]);
  return r.isEmpty ? null : r.first.columnAt(0) as String?;
}

const _insertChapter = 'INSERT INTO chapters (series, pos, id, title, number, posted, pages, language, groups) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)';

/// [series]' chapter list replaced by [list].
List<Op> chapterOps(String series, List<Chapter> list) => [
      ('DELETE FROM chapters WHERE series = ?', [series]),
      for (final (i, c) in list.indexed)
        (_insertChapter, [series, i, c.id, c.title, c.number, c.posted?.toIso8601String(), c.pages, c.language, c.groups.isEmpty ? null : jsonEncode(c.groups)]),
      (staleSeries, [series]),
    ];

void runOps(Database db, List<Op> ops) {
  final cache = <String, PreparedStatement>{};
  try {
    for (final (sql, args) in ops) {
      (cache[sql] ??= db.prepare(sql)).execute(args);
    }
  } finally {
    for (final st in cache.values) {
      st.close();
    }
  }
}

Chapter chapterFrom(Row r, [ChapterRepeats? repeats]) {
  final json = r['groups'] as String?, language = r['language'] as String;
  final groups = json == null ? const <String>[] : [for (final g in jsonDecode(json) as List) '$g'];
  return Chapter(
    id: r['id'] as String,
    title: r['title'] as String,
    number: (r['number'] as num?)?.toDouble(),
    posted: r['posted'] == null ? null : DateTime.tryParse(r['posted'] as String),
    pages: r['pages'] as int,
    language: repeats?.language(language) ?? language,
    groups: repeats?.groups(groups) ?? groups,
  );
}

List<Chapter> readChapters(Database db, String series) {
  final repeats = ChapterRepeats();
  return [
    for (final r in db.select('SELECT id, title, number, posted, pages, language, groups FROM chapters WHERE series = ? ORDER BY pos', [series])) chapterFrom(r, repeats),
  ];
}
