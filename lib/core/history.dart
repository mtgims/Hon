import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:sqlite3/sqlite3.dart';

import 'change.dart';
import 'db.dart';
import 'hon_db.dart';
import 'models.dart';
import 'settings.dart';
import 'store.dart';
import 'telemetry.dart';

/// A reading with its gallery: what the reader records and the History screen shows.
class HistoryEntry {
  final Gallery gallery;
  int page;
  DateTime at;

  /// Marked read by hand: counts as read, but History doesn't list it.
  bool marked;

  /// Removed from History's list; its progress still counts. Reading it again lists it again.
  bool hidden;

  /// Read to its end before and opened again: still read, wherever [page] is now.
  bool read;
  HistoryEntry(this.gallery, this.page, this.at, {this.marked = false, this.hidden = false, this.read = false});

  /// Read, not only marked, and on History's list: what "last read" goes by.
  bool get shown => !marked && !hidden;
}

/// What History keeps in memory of a reading: where, when and how far, without the gallery's
/// details, which stay in the database.
class Progress {
  final String seriesKey, chapter;
  int page;

  /// The chapter's page count when it was read; 0 when unknown.
  final int pages;
  final double? number;
  DateTime at;
  bool marked, hidden, read;
  Progress(this.seriesKey, this.chapter, this.page, this.at, {this.pages = 0, this.number, this.marked = false, this.hidden = false, this.read = false});

  factory Progress.of(HistoryEntry e) => Progress(e.gallery.seriesKey, e.gallery.chapter, e.page, e.at,
      pages: e.gallery.pages, number: e.gallery.chapterNumber, marked: e.marked, hidden: e.hidden, read: e.read);

  Progress copy() => Progress(seriesKey, chapter, page, at, pages: pages, number: number, marked: marked, hidden: hidden, read: read);

  String get key => chapter.isEmpty ? seriesKey : '$seriesKey#$chapter';
  bool get shown => !marked && !hidden;
}

/// A series' reading: its chapters History has, by chapter id, and the one read last.
class _Reading {
  final chapters = <String, Progress>{};
  Progress? last;

  void add(Progress e) {
    chapters[e.chapter] = e;
    if (e.shown && (last == null || e.at.isAfter(last!.at))) last = e;
  }

  /// [old] became [e]. False when that can't be told without counting again.
  bool replace(Progress old, Progress e) {
    chapters[e.chapter] = e;
    if (e.shown && (last == null || !e.at.isBefore(last!.at))) {
      last = e;
      return true;
    }
    return !identical(last, old);
  }

  /// [last] again from the chapters, after one of them changed where it is or went.
  void recount() {
    last = null;
    for (final e in chapters.values) {
      if (e.shown && (last == null || e.at.isAfter(last!.at))) last = e;
    }
  }
}


const _upsertRow = '''
INSERT INTO history (series, chapter, page, at, pages, title, number, posted, gallery, marked, hidden, read)
VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
ON CONFLICT (series, chapter) DO UPDATE SET page = excluded.page, at = excluded.at, pages = excluded.pages,
  title = excluded.title, number = excluded.number, posted = excluded.posted, gallery = excluded.gallery,
  marked = excluded.marked, hidden = excluded.hidden, read = excluded.read''';

// Brought in from a history.json an older Hon wrote after this one moved it: what was read later wins.
const _mergeRow = '$_upsertRow WHERE excluded.at > history.at';

const _progressRow = 'UPDATE history SET page = ?, at = ?, marked = ?, hidden = ?, read = ? WHERE series = ? AND chapter = ?';
const _deleteRow = 'DELETE FROM history WHERE series = ? AND chapter = ?';
const _upsertSeries = 'INSERT INTO series (key, details) VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET details = excluded.details';
const _keepSeries = 'INSERT INTO series (key, details) VALUES (?, ?) ON CONFLICT (key) DO NOTHING';

/// What was read, kept in hon.db; in memory only each reading's [Progress].
///
/// Its parts are series keys: a series' part moves when anything read in it does.
class History extends ChangeNotifier with Store {
  final Db db;
  final Settings settings;

  /// history.json beside it: brought in the first time, and again when an older Hon wrote it
  /// since. It's never written.
  final String? json;
  History(this.db, this.settings, {this.json}) {
    db.addWriter(_delta);
  }

  /// In memory: for tests and runs that keep nothing.
  factory History.memory(Settings settings, {String? json}) => History(Db.memory(honSchema), settings, json: json);

  Map<String, Progress> entries = {};

  Future<void> load() async {
    _edited.clear();
    try {
      await _import();
    } on StateError {
      // Read below, which says what's wrong.
    }
    await reload();
  }

  /// Whether history.json is to be brought in first ([bringIn]).
  Future<bool> toBringIn() async {
    final (mark, had) = await _mark();
    return mark != null && mark != had;
  }

  Future<void> bringIn() => _import();

  /// Reads the index from hon.db. Readings made meanwhile and not yet written stay.
  Future<void> reload() async {
    final pending = {for (final k in _dirty.keys) k: entries[k]};
    try {
      final (entries, series) = await _readIndex();
      for (final MapEntry(:key, :value) in pending.entries) {
        if (value == null) {
          entries.remove(key);
        } else {
          entries[key] = value;
        }
      }
      this.entries = entries;
      _bySeries = pending.isEmpty ? series : _summary(entries);
    } on StateError {
      // hon.db couldn't be opened: Hon starts without it, says so ([Db.unreadable]) and writes
      // nothing there.
      entries = {};
      _bySeries = null;
    }
    changedAll();
  }

  Future<(String?, String?)> _mark() async {
    final path = json;
    if (path == null || db.unreadable != null) return (null, null);
    final f = File(path);
    if (!await f.exists()) return (null, null);
    final stat = await f.stat();
    try {
      return ('${stat.modified.microsecondsSinceEpoch}:${stat.size}', await db.read(readMeta, 'history.json'));
    } on Object {
      return (null, null);
    }
  }

  Future<(Map<String, Progress>, Map<String, _Reading>)> _readIndex() async {
    try {
      return await Telemetry.span('history.index', () => db.read(_index, null));
    } on DbDamaged {
      await db.recover();
      await _import(again: true);
      return await db.read(_index, null);
    }
  }

  /// history.json, the first time or when an older Hon wrote it since it was last brought in
  /// (its time and size differ). [again]: the database was replaced by an older copy or started
  /// empty, so it's brought in whatever was noted.
  Future<void> _import({bool again = false}) async {
    final (mark, had) = await _mark();
    if (mark == null || (had == mark && !again)) return;
    final path = json!;
    final ops = await Telemetry.span('history.import', () => JsonFile(path, persist: false).readAs((j) => _importOps(j, merge: had != null)));
    if (ops == null) return;
    await db.writeNow([...ops, (staleAll, const []), ('INSERT OR REPLACE INTO meta (key, value) VALUES (?, ?)', ['history.json', mark])]);
  }

  static List<Op> _importOps(Object? j, {required bool merge}) {
    final ops = <Op>[];
    final carried = <String>{};
    for (final e in _parse(j).values) {
      final g = e.gallery;
      if (g.chapter.isNotEmpty && carried.add(g.seriesKey)) ops.add((merge ? _keepSeries : _upsertSeries, [g.seriesKey, _details(g)]));
      final (sql, args) = _row(e);
      ops.add((merge ? _mergeRow : sql, args));
    }
    return ops;
  }

  /// Whether anything of the series was read: most of a big library wasn't, and its unread
  /// counts then need no lookup per chapter.
  bool anyIn(String seriesKey) => _series.containsKey(seriesKey);

  /// When something of the series was last read (not marked or hidden); null if never.
  DateTime? lastReadIn(String seriesKey) => _series[seriesKey]?.last?.at;

  // Per series, kept up to date by every change; a change to one series counts only that one again.
  Map<String, _Reading>? _bySeries;
  Map<String, _Reading> get _series {
    final m = _bySeries ??= Telemetry.time<Map<String, _Reading>>('history.bySeries', () => _summary(entries), () => {'entries': entries.length});
    for (final k in _edited) {
      m[k]?.recount();
    }
    _edited.clear();
    return m;
  }

  // Series with entries changed where they are (marked, hidden), counted again once when next asked:
  // marking a long series read changes every chapter.
  final _edited = <String>{};

  static Map<String, _Reading> _summary(Map<String, Progress> entries) {
    final m = <String, _Reading>{};
    for (final e in entries.values) {
      (m[e.seriesKey] ??= _Reading()).add(e);
    }
    return m;
  }

  /// history.json as Hon wrote it before hon.db: chapters carry no series details, which one
  /// entry of the series carries.
  static Map<String, HistoryEntry> _parse(Object? j) {
    final entries = <String, HistoryEntry>{};
    if (j is! List) throw const FormatException('Not a list');
    final series = <String, Gallery>{};
    for (final e in j) {
      final g = e['gallery'] as Map;
      if (g['title'] != null) series.putIfAbsent('${g['source'] ?? 'local'}:${g['id'] ?? ''}', () => Gallery.fromJson(g.cast<String, dynamic>()));
    }
    for (final e in j) {
      final m = (e['gallery'] as Map).cast<String, dynamic>();
      final s = m['title'] == null ? series['${m['source'] ?? 'local'}:${m['id'] ?? ''}'] : null;
      final g = s == null ? Gallery.fromJson(m) : _chapterOf(s, m);
      entries[g.key] = HistoryEntry(g, (e['page'] as num).toInt(),
          DateTime.tryParse('${e['at']}') ?? DateTime(2000), marked: e['marked'] == true, hidden: e['hidden'] == true, read: e['read'] == true);
    }
    return entries;
  }

  @visibleForTesting
  static Map<String, HistoryEntry> parseJson(Object? j) => _parse(j);

  static Gallery _chapterOf(Gallery s, Map<String, dynamic> m) => Gallery(
        source: s.source,
        id: s.id,
        title: s.title,
        titleAlt: s.titleAlt,
        category: s.category,
        uploader: s.uploader,
        thumb: s.thumb,
        url: s.url,
        description: s.description,
        pages: (m['pages'] as num?)?.toInt() ?? 0,
        favorites: s.favorites,
        rating: s.rating,
        posted: DateTime.tryParse('${m['posted']}'),
        tags: s.tags,
        chapter: '${m['chapter'] ?? ''}',
        chapterTitle: m['chapterTitle'] as String? ?? '',
        chapterNumber: (m['chapterNumber'] as num?)?.toDouble(),
      );

  /// A series' details as `series` keeps them: the gallery without what's the chapter's own.
  static String _details(Gallery g) {
    final j = g.toJson()
      ..remove('chapter')
      ..remove('chapterTitle')
      ..remove('chapterNumber')
      ..remove('pages')
      ..remove('posted');
    return jsonEncode(j);
  }

  static Op _row(HistoryEntry e) {
    final g = e.gallery;
    return (_upsertRow, [
      g.seriesKey, g.chapter, e.page, e.at.microsecondsSinceEpoch, g.pages, g.chapterTitle, g.chapterNumber, g.posted?.toIso8601String(),
      g.chapter.isEmpty ? encodedGallery(g) : null, e.marked ? 1 : 0, e.hidden ? 1 : 0, e.read ? 1 : 0,
    ]);
  }

  // ---------------------------------------------------------------- writing

  // Readings made in this run and not written yet, with their galleries.
  final _fresh = <String, HistoryEntry>{};
  // Readings whose progress changed, or that went (null).
  final _dirty = <String, (String, String)>{};
  bool _cleared = false;
  // The details last written per series in this run, so page turns don't write them again.
  final _detailsWritten = <String, String>{};

  List<Op> _delta() {
    final ops = <Op>[];
    if (_cleared) {
      ops
        ..add(('DELETE FROM history', const []))
        ..add(('DELETE FROM series', const []))
        ..add((staleAll, const []));
      _detailsWritten.clear();
      _cleared = false;
    }
    for (final MapEntry(key: k, value: (series, chapter)) in _dirty.entries) {
      final p = entries[k];
      if (p == null) {
        ops.add((_deleteRow, [series, chapter]));
      } else if (_fresh[k] case final e?) {
        final g = e.gallery;
        if (g.chapter.isNotEmpty) {
          final d = _details(g);
          if (_detailsWritten[g.seriesKey] != d) {
            ops.add((_upsertSeries, [g.seriesKey, d]));
            _detailsWritten[g.seriesKey] = d;
          }
        }
        e
          ..page = p.page
          ..at = p.at
          ..marked = p.marked
          ..hidden = p.hidden
          ..read = p.read;
        ops.add(_row(e));
      } else {
        ops.add((_progressRow, [p.page, p.at.microsecondsSinceEpoch, p.marked ? 1 : 0, p.hidden ? 1 : 0, p.read ? 1 : 0, series, chapter]));
      }
    }
    for (final series in {for (final (series, _) in _dirty.values) series}) {
      ops.add((staleSeries, [series]));
    }
    _dirty.clear();
    _fresh.clear();
    return ops;
  }

  // Series changed since they were last told, told together once the change is done.
  final _touched = <String>{};

  void _dirtied(Progress p) {
    _touched.add(p.seriesKey);
    _dirty[p.key] = (p.seriesKey, p.chapter);
  }

  void _save() {
    db.schedule();
    _tell();
  }

  void _tell({bool quiet = false}) {
    final parts = [..._touched];
    _touched.clear();
    changed(parts, quiet: quiet);
  }

  // Written a few seconds after the last page turn, or when the reader closes or the app leaves.
  static const _whileReading = Duration(seconds: 5);

  /// [quiet] is for page turns: saved, but listeners only hear at [settle], so turning a page
  /// doesn't rebuild everything showing progress.
  void record(Gallery g, int page, {bool quiet = false}) {
    if (!settings.b('priv.history')) return;
    final old = entries[g.key];
    final e = HistoryEntry(g, page, DateTime.now());
    final p = Progress.of(e);
    p.read = e.read = old != null && _finished(old, g.pages) && !_atEnd(p, g.pages);
    _putFresh(e, p);
    final known = old != null;
    if (quiet && known) {
      _quiet = true;
      db.schedule(after: _whileReading);
      _tell(quiet: true);
    } else {
      _save();
    }
  }

  bool _quiet = false;

  void _putFresh(HistoryEntry e, Progress p) {
    _fresh[p.key] = e;
    _put(p);
  }

  void _put(Progress e) {
    final old = entries[e.key];
    entries[e.key] = e;
    _dirtied(e);
    final r = _bySeries?[e.seriesKey];
    if (old == null) {
      if (_bySeries case final m?) (m[e.seriesKey] ??= _Reading()).add(e);
    } else if (r != null && !r.replace(old, e)) {
      r.recount();
    }
  }

  Progress? _remove(String key) {
    final e = entries.remove(key);
    if (e == null) return null;
    _fresh.remove(key);
    _dirtied(e);
    if (_bySeries?[e.seriesKey] case final r?) {
      r.chapters.remove(e.chapter);
      if (r.chapters.isEmpty) {
        _bySeries!.remove(e.seriesKey);
      } else if (identical(r.last, e)) {
        r.recount();
      }
    }
    return e;
  }

  /// For changes made to an entry where it is.
  void _changed(Progress? e) {
    if (e == null) return;
    _dirtied(e);
    if (_bySeries != null) _edited.add(e.seriesKey);
  }

  /// Read to the last page once, or marked read.
  bool finished(Gallery g) => finishedKey(g.key, g.pages);

  /// At its last page now, or marked read: a reading [finished] but opened again isn't.
  bool atEnd(Gallery g) => _atEnd(entries[g.key], g.pages);

  /// [pages] is used when the reading didn't record a page count.
  bool finishedKey(String key, int pages) => _finished(entries[key], pages);

  /// [finishedKey] for the series' chapters by id ('' for a title without chapters); null when
  /// nothing of it was read. Looking chapters up within their series spares a key per chapter.
  bool Function(String chapter, int pages)? finishedIn(String seriesKey) {
    final r = _series[seriesKey];
    return r == null ? null : (chapter, pages) => _finished(r.chapters[chapter], pages);
  }

  static bool _finished(Progress? h, int pages) => h != null && (h.read || _atEnd(h, pages));

  /// Whether [h] says its chapter of [pages] pages was read: for code that has the rows itself.
  static bool isFinished(Progress? h, int pages) => _finished(h, pages);

  static bool _atEnd(Progress? h, int pages) {
    if (h == null) return false;
    final n = h.pages > 0 ? h.pages : pages;
    return h.marked || (n > 0 && h.page >= n - 1);
  }

  void settle() {
    if (!_quiet) return;
    _quiet = false;
    _save();
  }

  /// Ones being read move to their last page; the rest get a mark. Nothing is kept while
  /// history is off.
  void markRead(Iterable<Gallery> galleries) {
    if (!settings.b('priv.history')) return;
    final now = DateTime.now();
    for (final g in galleries) {
      final e = entries[g.key];
      if (e == null) {
        final n = HistoryEntry(g, g.pages > 0 ? g.pages - 1 : 0, now, marked: true);
        _putFresh(n, Progress.of(n));
        continue;
      }
      final pages = e.pages > 0 ? e.pages : g.pages;
      if (pages > 0) {
        e
          ..page = pages - 1
          ..read = false;
      } else {
        e.marked = true;
      }
      _changed(e);
    }
    _save();
  }

  /// Read and marked chapters become unread.
  void markUnread(Iterable<String> keys) {
    var changed = false;
    for (final k in keys) {
      changed = _remove(k) != null || changed;
    }
    if (changed) _save();
  }

  /// Sets [moved] unless what's there was read later. Returns each key's progress before, for
  /// [putBack].
  Map<String, Progress?> put(Iterable<HistoryEntry> moved) {
    final before = <String, Progress?>{};
    for (final e in moved) {
      final had = entries[e.gallery.key];
      if (had != null && had.at.isAfter(e.at)) continue;
      before[e.gallery.key] = had?.copy();
      _putFresh(e, Progress.of(e));
    }
    if (before.isNotEmpty) _save();
    return before;
  }

  /// What [put] changed goes back. A reading that was there gets its progress back; its row
  /// keeps the gallery [put] gave it, which is of the same chapter.
  void putBack(Map<String, Progress?> before) {
    for (final MapEntry(:key, :value) in before.entries) {
      if (value == null) {
        _remove(key);
      } else {
        _fresh.remove(key);
        _put(value);
      }
    }
    if (before.isNotEmpty) _save();
  }

  void clear() {
    entries.clear();
    _bySeries = null;
    _edited.clear();
    _touched.clear();
    _fresh.clear();
    _dirty.clear();
    _cleared = true;
    db.schedule();
    changedAll();
  }

  /// One per series (or gallery), newest first: the chapter read last. Kept until the history
  /// changes; only those are sorted, not every chapter ever read.
  List<Progress> get latest {
    if (_latest case (final at, final l) when at == generation) return l;
    final l = List<Progress>.unmodifiable([for (final r in _series.values) ?r.last]..sort((a, b) => b.at.compareTo(a.at)));
    _latest = (generation, l);
    return l;
  }

  (int, List<Progress>)? _latest;

  /// [latest] with their galleries, from the database.
  Future<List<HistoryEntry>> latestEntries() async {
    final l = latest;
    if (l.isEmpty) return const [];
    // What's still to be written is written first, so every row is there.
    await db.flush().then((_) {}, onError: (Object _) {});
    final rows = await db.read(_galleries, [for (final p in l) (p.seriesKey, p.chapter)]);
    return [
      for (final p in l)
        if (rows[p.key] case final g?) HistoryEntry(g, p.page, p.at, marked: p.marked, hidden: p.hidden, read: p.read),
    ];
  }

  /// Every reading of the series with its gallery, by key, from the database.
  Future<Map<String, HistoryEntry>> entriesIn(String seriesKey) async {
    final mine = [...?_series[seriesKey]?.chapters.values];
    if (mine.isEmpty) return const {};
    await db.flush().then((_) {}, onError: (Object _) {});
    final rows = await db.read(_galleries, [for (final p in mine) (p.seriesKey, p.chapter)]);
    return {
      for (final p in mine)
        if (rows[p.key] case final g?) p.key: HistoryEntry(g, p.page, p.at, marked: p.marked, hidden: p.hidden, read: p.read),
    };
  }

  /// Takes a series (or gallery) off the list, keeping what was read. Returns what to [unhide].
  List<String> hide(String seriesKey) {
    final keys = [
      for (final e in _series[seriesKey]?.chapters.values ?? const <Progress>[])
        if (!e.hidden && !e.marked) e.key
    ];
    for (final k in keys) {
      _changed(entries[k]!..hidden = true);
    }
    if (keys.isNotEmpty) _save();
    return keys;
  }

  void unhide(List<String> keys) {
    for (final k in keys) {
      _changed(entries[k]?..hidden = false);
    }
    _save();
  }
}

// ---------------------------------------------------------------- run where the database is

/// Every reading's progress, by column.
/// The progress index, made on the database's isolate: sending it costs the UI thread nothing,
/// building it would.
(Map<String, Progress>, Map<String, _Reading>) _index(Database db, Object? _) {
  final entries = <String, Progress>{}, seen = <String, String>{};
  for (final r in db.select('SELECT series, chapter, page, pages, number, at, marked, hidden, read FROM history')) {
    final s = r.columnAt(0) as String, f = r.columnAt(6) as int;
    final e = Progress(seen.putIfAbsent(s, () => s), r.columnAt(1) as String, r.columnAt(2) as int,
        DateTime.fromMicrosecondsSinceEpoch(r.columnAt(5) as int),
        pages: r.columnAt(3) as int, number: (r.columnAt(4) as num?)?.toDouble(),
        marked: f != 0, hidden: r.columnAt(7) as int != 0, read: r.columnAt(8) as int != 0);
    entries[e.key] = e;
  }
  return (entries, History._summary(entries));
}

/// The galleries of [keys] (series, chapter), by their history key.
Map<String, Gallery> _galleries(Database db, List<(String, String)> keys) {
  final out = <String, Gallery>{};
  final details = <String, Gallery?>{};
  final row = db.prepare('SELECT pages, title, number, posted, gallery FROM history WHERE series = ? AND chapter = ?');
  final ser = db.prepare('SELECT details FROM series WHERE key = ?');
  try {
    for (final (series, chapter) in keys) {
      final r = row.select([series, chapter]);
      if (r.isEmpty) continue;
      final x = r.first;
      final key = chapter.isEmpty ? series : '$series#$chapter';
      if (chapter.isEmpty) {
        final j = x['gallery'] as String?;
        if (j != null) out[key] = Gallery.fromJson((jsonDecode(j) as Map).cast<String, dynamic>());
        continue;
      }
      final s = details.putIfAbsent(series, () {
        final d = ser.select([series]);
        return d.isEmpty ? null : Gallery.fromJson((jsonDecode(d.first.columnAt(0) as String) as Map).cast<String, dynamic>());
      });
      if (s == null) continue;
      out[key] = History._chapterOf(s, {'pages': x['pages'], 'posted': x['posted'], 'chapter': chapter, 'chapterTitle': x['title'], 'chapterNumber': x['number']});
    }
  } finally {
    row.close();
    ser.close();
  }
  return out;
}
