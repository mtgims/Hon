import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:sqlite3/sqlite3.dart';

import 'chapter_filter.dart';
import 'history.dart';
import 'hon_db.dart';
import 'l10n.dart';
import 'mihon_backup.dart';
import 'mihon_undone.dart';
import 'migrate.dart';
import 'models.dart';
import 'settings.dart';
import 'shelf.dart';
import 'telemetry.dart';

/// A site's name without what apps write differently (“Weeb Central”, “WeebCentral”).
String siteKey(String name) => name.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '');

/// What a backup holds, for showing before anything is brought in.
class MihonLook {
  MihonLook._(this._file, this._keys, this._names, {required this.titles, required this.onlyRead, required this.read, required this.categories, required this.sources});

  /// As it was when it was looked at: what's brought in is what was shown.
  final Uint8List _file;
  final List<String> _keys;
  final Map<String, String> _names;

  /// Titles in Mihon's library, those only read there (brought into History), and chapters read in
  /// all of them.
  final int titles, onlyRead, read;
  final List<String> categories;

  /// Those with most titles first.
  final List<({String id, String name, int titles})> sources;
}

/// How an import went.
typedef MihonResult = ({int added, int there, int readings});

/// An import that can be undone, also after a restart.
typedef MihonDone = ({DateTime at, int titles});

/// Brings a Mihon backup into the library. It only adds: a title already here stays as it is, and
/// what was read is joined ([ReadingWriter.join]). All of it goes into hon.db in one transaction,
/// with what [undo] needs.
class MihonImport extends ChangeNotifier {
  MihonImport(this.shelf, this.history, this.settings, {required this.nameSources, this.clock = DateTime.now});
  final Shelf shelf;
  final History history;
  final Settings settings;

  /// Keeps the names of Mihon's sources, for titles whose source isn't installed.
  final void Function(Map<String, String> names) nameSources;

  final DateTime Function() clock;

  /// How long an import can be undone.
  static const undoable = Duration(days: 7);

  bool get busy => _busy;
  var _busy = false;

  /// Throws a [FormatException] that says why when [file] isn't a whole backup.
  static Future<MihonLook> look(Uint8List file) async {
    if (file.length > MihonBackup.maxBytes) throw FormatException(tr('The file is too large'));
    return Isolate.run(() => _look(file));
  }

  /// Everything in the backup, or nothing when it throws.
  Future<MihonResult> bringIn(MihonLook l) => _alone(() async {
        await shelf.db.backupNow();
        nameSources(l._names);
        final mine = {for (final c in shelf.categories.reversed) c.name.toLowerCase(): c.id};
        final made = <ShelfCategory>[];
        for (final name in l.categories) {
          mine.putIfAbsent(name.toLowerCase(), () {
            final c = shelf.addCategory(name);
            made.add(c);
            return c.id;
          });
        }
        final moved = <String, ReadingMove>{};
        for (final k in l._keys) {
          final at = shelf.whereNow(k), e = at == k ? null : shelf[at];
          if (e != null) moved[k] = (from: e.gallery, to: e.gallery, filter: settings.chapterFilterFor(at));
        }
        try {
          final (added, longer, result) = await Telemetry.span(
              'library.mihon',
              () => history.changeThere(
                  _bringIn,
                  (
                    file: l._file,
                    categories: mine,
                    made: {for (final c in made) c.id: c.name},
                    moved: moved,
                    readings: settings.b('priv.history'),
                    now: clock(),
                  ),
                  {...l._keys, for (final m in moved.values) m.to.seriesKey}));
          shelf.adopt(added, longer: longer);
          return result;
        } catch (_) {
          for (final c in made) {
            shelf.deleteCategory(c.id);
          }
          rethrow;
        }
      });

  /// The last import, when it can be undone.
  Future<MihonDone?> last() async {
    final r = await shelf.db.read(_lastDone, clock());
    return r == null ? null : (at: r.$1, titles: r.$2);
  }

  /// Notes where imported titles went, so [undo] takes them out from there.
  Future<void> followed(Migration m) async {
    final went = [for (final c in m.readings) if (c.from.startsWith(mihonPrefix)) if (m.arrived[c.from] case final to?) (to, c)];
    if (went.isEmpty) return;
    try {
      await shelf.db.change(_follow, went);
    } on StateError {
      // Without a note, undo leaves the title where it went.
    }
  }

  /// Takes the last import back, also from the sources its titles moved to. One the user moved on
  /// from there, or with something read or marked since, stays with its progress. How many left
  /// the library. [bringBack] returns all of it.
  Future<int> undo() => _alone(() async {
        await shelf.db.backupNow();
        final at = clock(), series = await shelf.db.read(_lastSeries, at), now = _whereNow(series);
        final (gone, made) = await history.changeThere(
            _undo, (now: now, at: at, categories: [for (final c in shelf.categories) c.toJson()]), {...series, ...now.values});
        final out = gone.where((k) => shelf[k] != null).length;
        shelf.forget(gone);
        for (final MapEntry(key: id, value: name) in made.entries) {
          if (shelf.categories.any((c) => c.id == id && c.name == name) && !shelf.entries.values.any((e) => e.categories.contains(id))) shelf.deleteCategory(id);
        }
        return out;
      });

  Map<String, String> _whereNow(List<String> series) =>
      {for (final k in series) if (shelf.whereNow(k) case final at when at != k && shelf[at] != null) k: at};

  /// How many titles [undo] would take out and leave, or null when there's nothing to undo.
  Future<({int go, int stay})?> wouldUndo() async {
    await history.flush().then((_) {}, onError: (Object _) {});
    final at = clock();
    return shelf.db.read(_wouldUndo, (now: _whereNow(await shelf.db.read(_lastSeries, at)), at: at));
  }

  /// The imports undone, newest first.
  Future<List<UndoneImport>> undone() => shelf.db.read(undoneImports, null);

  /// Puts back what an undo took out, with its categories and what was read. How many titles.
  Future<int> bringBack(UndoneImport u) => _alone(() async {
        await shelf.db.backupNow();
        final needs = await shelf.db.read(undoneNeeds, u.key);
        if (needs == null) return 0;
        // One brought in again since is wherever it is now.
        final there = {for (final k in needs.titles) if (shelf[k] != null || shelf[shelf.whereNow(needs.from[k] ?? k)] != null) k};
        final room = shelf.expect(needs.categories, {for (final at in needs.titles) if (needs.from[at] case final k? when k != at && !there.contains(at)) k: at});
        try {
          final (added, longer) = await history.changeThere(bringUndoneBack, (key: u.key, there: there, categories: room.ids), needs.series.toSet());
          shelf.adopt(added, longer: longer);
          return added.length;
        } catch (_) {
          room.undo();
          rethrow;
        }
      });

  Future<T> _alone<T>(Future<T> Function() f) async {
    if (_busy) throw StateError(tr('An import is already going on'));
    _busy = true;
    notifyListeners();
    try {
      return await f();
    } finally {
      _busy = false;
      notifyListeners();
    }
  }
}

MihonLook _look(Uint8List file) {
  final b = MihonBackup.read(file);
  final by = <String, int>{}, mine = [for (final t in b.titles) if (t.favorite) t];
  for (final t in mine) {
    by.update(t.gallery.source, (n) => n + 1, ifAbsent: () => 1);
  }
  return MihonLook._(
    file,
    {for (final t in b.titles) t.gallery.seriesKey}.toList(),
    b.sources,
    titles: mine.length,
    onlyRead: b.titles.length - mine.length,
    read: b.titles.fold(0, (n, t) => n + t.readings.where((r) => r.read).length),
    categories: b.categories,
    sources: [for (final MapEntry(:key, :value) in by.entries) (id: key, name: b.sources[key]!, titles: value)]..sort((a, b) => b.titles - a.titles),
  );
}

// ---------------------------------------------------------------- run where the database is

/// The time of a reading Mihon has no date for: any with one is later.
final _undated = DateTime(2000);

typedef _Job = ({
  Uint8List file,
  Map<String, String> categories,
  Map<String, String> made,
  Map<String, ReadingMove> moved,
  bool readings,
  DateTime now,
});

(List<ShelfEntry>, List<String>, MihonResult) _bringIn(Database db, _Job job) {
  final backup = MihonBackup.read(job.file);
  final w = ReadingWriter(db);
  final added = <ShelfEntry>[], longer = <String, List<String>>{};
  final before = <ReadingBefore>[], hid = <String, List<String>>{};
  final here = {for (final r in db.select('SELECT key FROM titles')) r.columnAt(0) as String};
  var there = 0;
  try {
    for (final t in backup.titles) {
      final g = t.gallery, key = g.seriesKey, moved = job.moved[key];
      if (!t.favorite) {
        // Only what was read there.
      } else if (moved == null && here.add(key)) {
        final details = Gallery.fromJson(g.toJson())..chapters = [];
        final e = ShelfEntry(details, t.added ?? job.now, categories: [for (final c in t.categories) ?job.categories[c.toLowerCase()]]);
        runOps(db, [insertTitle(e), ...chapterOps(key, g.chapters)]);
        added.add(e);
      } else {
        there++;
        if (moved == null) {
          final old = readChapters(db, key), known = {for (final c in old) c.id};
          final more = [for (final c in g.chapters) if (!known.contains(c.id)) c];
          if (more.isNotEmpty) {
            runOps(db, chapterOps(key, [...old, ...more]));
            (longer[key] ??= []).addAll([for (final c in more) c.id]);
          }
        }
      }
      if (!job.readings || t.readings.isEmpty) continue;
      w.describe(g, keep: true);
      for (final r in t.readings) {
        final undated = r.at == null;
        final chapter = g.chapterOf(r.chapter);
        // Mihon often keeps page 0 for a chapter read to its end, and never how many it has.
        if (r.read) chapter.pages = r.page + 1;
        final b = w.join(HistoryEntry(chapter, r.page, r.at ?? _undated,
            marked: undated && r.read, hidden: undated && !r.read, read: r.read && !undated));
        if (b != null) before.add(b);
      }
      if (moved == null) continue;
      final to = Gallery.fromJson(moved.to.toJson())..chapters = readChapters(db, moved.to.seriesKey);
      final copied = copyReadingsIn(db, [(from: g, to: to, filter: moved.filter)]).single;
      before.addAll(copied.before);
      if (copied.hid.isNotEmpty) (hid[key] ??= []).addAll(copied.hid);
    }
  } finally {
    w.close();
  }
  if (added.isNotEmpty || longer.isNotEmpty || before.isNotEmpty) {
    final readings = <String, List<Object?>>{};
    for (final b in before) {
      (readings[b.series] ??= []).add([b.chapter, b.wrote, b.row]);
    }
    db.execute('INSERT INTO meta (key, value) VALUES (?, ?)', [
      '$importRecord${'${job.now.microsecondsSinceEpoch}'.padLeft(20, '0')}',
      jsonEncode({
        'at': job.now.microsecondsSinceEpoch,
        'titles': [for (final e in added) e.key],
        'chapters': longer,
        'categories': job.made,
        'readings': readings,
        'hid': hid,
      }),
    ]);
  }
  return (added, longer.keys.toList(), (added: added.length, there: there, readings: before.length));
}

/// The last import, while it can be undone at [now].
(String, Map)? _last(Database db, DateTime now) {
  final r = db.select("SELECT key, value FROM meta WHERE key LIKE '$importRecord%' ORDER BY key DESC LIMIT 1").firstOrNull;
  if (r == null) return null;
  final j = jsonDecode(r['value'] as String) as Map;
  return now.difference(DateTime.fromMicrosecondsSinceEpoch(j['at'] as int)) >= MihonImport.undoable ? null : (r['key'] as String, j);
}

(DateTime, int)? _lastDone(Database db, DateTime now) => switch (_last(db, now)) {
      null => null,
      (_, final r) => (DateTime.fromMicrosecondsSinceEpoch(r['at'] as int), (r['titles'] as List).length),
    };

List<String> _lastSeries(Database db, DateTime now) => switch (_last(db, now)) {
      null => const [],
      (_, final r) => {...(r['titles'] as List).cast<String>(), ...(r['readings'] as Map).keys.cast<String>(), ...(r['hid'] as Map).keys.cast<String>()}.toList(),
    };

Object? _follow(Database db, List<(String, CopiedReadings)> went) {
  for (final (to, c) in went) {
    db.execute('INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)', [
      '$movedRecord${c.from}',
      jsonEncode({
        'to': to,
        'readings': {to: [for (final b in c.before) [b.chapter, b.wrote, b.row]]},
        'hid': {c.from: c.hid},
      }),
    ]);
  }
  return null;
}

List<ReadingBefore> _noted(Map r, String series) => [
      for (final x in (r['readings'] as Map)[series] as List? ?? const [])
        if (x case [final String chapter, final List wrote, final List? row]) (series: series, chapter: chapter, wrote: wrote, row: row),
    ];

/// What the import and a move since wrote for the title [k], now at [at] when that's another
/// source, or null when it stays: the user moved it on, or something in it was read or marked.
({List<ReadingBefore> joined, Map? note})? _undoing(Database db, ReadingWriter w, Map r, String k, String? at) {
  final note = switch (readMeta(db, '$movedRecord$k')) { final j? => jsonDecode(j) as Map, null => null };
  final joined = [..._noted(r, k), if (at != null && note != null) ..._noted(note, at)];
  if (at != null && note?['to'] != at || !{for (final b in joined) (b.series, b.chapter): b}.values.every(w.untouched)) return null;
  return (joined: joined, note: note);
}

({int go, int stay})? _wouldUndo(Database db, ({Map<String, String> now, DateTime at}) a) {
  final last = _last(db, a.at);
  if (last == null) return null;
  final w = ReadingWriter(db);
  try {
    var go = 0, stay = 0;
    for (final k in (last.$2['titles'] as List).cast<String>()) {
      // One the user took out since is neither.
      if (readTitles(db, [a.now[k] ?? k]).isEmpty) continue;
      _undoing(db, w, last.$2, k, a.now[k]) == null ? stay++ : go++;
    }
    return (go: go, stay: stay);
  } finally {
    w.close();
  }
}

/// `now`: where titles are that went to another source since. Gives those taken out, and the
/// categories the import made. What it takes out is kept ([UndoneWriter]).
(List<String>, Map<String, String>) _undo(Database db, ({Map<String, String> now, DateTime at, List<Map<String, dynamic>> categories}) a) {
  final now = a.now, last = _last(db, a.at);
  if (last == null) return (const [], const {});
  final (key, r) = last;
  final w = ReadingWriter(db), added = (r['titles'] as List).cast<String>();
  final kept = UndoneWriter(
      db,
      {...added, ...(r['readings'] as Map).keys.cast<String>(), ...(r['hid'] as Map).keys.cast<String>(), ...(r['chapters'] as Map).keys.cast<String>(), ...now.values},
      [key, for (final k in added) '$movedRecord$k']);
  final from = <String, String>{};
  final gone = <String>[], stays = <String>{}, seen = <String>{};
  void show(Map from, String series) {
    for (final c in (from['hid'] as Map)[series] as List? ?? const []) {
      db.execute('UPDATE history SET hidden = 0 WHERE series = ? AND chapter = ?', [series, c]);
    }
  }

  try {
    for (final k in added) {
      final at = now[k], undoing = _undoing(db, w, r, k, at);
      db.execute('DELETE FROM meta WHERE key = ?', ['$movedRecord$k']);
      // A title that stays keeps all it came with.
      if (undoing == null) {
        stays.add(k);
        continue;
      }
      undoing.joined.reversed.forEach(w.takeBack);
      if (undoing.note case final note?) show(note, k);
      gone.add(at ?? k);
      from[at ?? k] = k;
      seen.addAll([k, ?at]);
    }
    for (final series in (r['readings'] as Map).keys.cast<String>()) {
      if (now.containsKey(series) || stays.contains(series) || seen.contains(series)) continue;
      _noted(r, series).reversed.forEach(w.takeBack);
      seen.add(series);
    }
  } finally {
    w.close();
  }
  for (final series in (r['hid'] as Map).keys.cast<String>()) {
    if (!now.containsKey(series)) show(r, series);
  }
  for (final MapEntry(key: series, value: ids) in (r['chapters'] as Map).cast<String, List>().entries) {
    if (now.containsKey(series) || stays.contains(series)) continue;
    runOps(db, chapterOps(series, [for (final c in readChapters(db, series)) if (!ids.contains(c.id)) c]));
  }
  final titles = kept.titles(gone);
  for (final k in gone) {
    db
      ..execute('DELETE FROM titles WHERE key = ?', [k])
      ..execute('DELETE FROM chapters WHERE series = ?', [k])
      ..execute('DELETE FROM summary WHERE series = ?', [k]);
  }
  for (final k in seen) {
    db.execute('DELETE FROM series WHERE key = ? AND NOT EXISTS (SELECT 1 FROM history WHERE series = ?)', [k, k]);
  }
  db.execute('DELETE FROM meta WHERE key = ?', [key]);
  final made = (r['categories'] as Map).cast<String, String>();
  kept.write(at: a.at, titles: titles, from: from, categories: a.categories, made: made.keys);
  return (gone, made);
}
